#!/usr/bin/env python3
"""고객사 파드 → 중앙 배포 API 연결 시험(scripts/precheck/50_link.sh가 파드 안에서 돌린다).

파이썬 표준 라이브러리만 쓴다(공개 python 이미지, 패키지 설치 없음, 읽기 전용 파일 시스템).
값은 Secret precheck-central(Secrets Manager venfit-customer-a/central → ExternalSecret)에서 환경 변수로 받는다.
  api_url, customer_id, customer_key, public_key_pem

확인하고 찍는 표시(한 줄에 하나)
  API_401_OK        키 없이 부르면 401
  MANIFEST_OK       고객사 키로 GET /manifest → S3 서명 URL → manifest.json(봉투) 받기
  SIG_OK            KMS 공개 키(ECDSA P-256)로 payload 서명 확인
  TAMPER_REJECT_OK  payload를 한 바이트 바꾸면 서명 확인이 실패
  SIGNAL_REJECT_OK  금지 필드(unit_price)가 섞인 신호는 400
  SIGNAL_202_OK     다섯 필드 신호 1건은 202
실패하면 같은 이름에 _FAIL을 붙여 찍는다.

CI 시험: link_test.py verify <공개 키 PEM> <원문 파일> <DER 서명 파일>  (맞으면 종료 코드 0)
"""
import base64
import datetime
import hashlib
import json
import os
import sys
import urllib.error
import urllib.request

# ---------- ECDSA P-256 (secp256r1) 확인. 표준 SEC 2 / FIPS 186-4 곡선 값 ----------
P = 0xFFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF
A = P - 3
B = 0x5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B
N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551
G = (0x6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296,
     0x4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5)


def _add(p1, p2):
    if p1 is None:
        return p2
    if p2 is None:
        return p1
    (x1, y1), (x2, y2) = p1, p2
    if x1 == x2 and (y1 + y2) % P == 0:
        return None
    if p1 == p2:
        lam = (3 * x1 * x1 + A) * pow(2 * y1, -1, P) % P
    else:
        lam = (y2 - y1) * pow(x2 - x1, -1, P) % P
    x3 = (lam * lam - x1 - x2) % P
    return x3, (lam * (x1 - x3) - y1) % P


def _mul(k, pt):
    out = None
    while k:
        if k & 1:
            out = _add(out, pt)
        pt = _add(pt, pt)
        k >>= 1
    return out


def _der_len(b, i):
    n = b[i]
    if n < 0x80:
        return n, i + 1
    k = n & 0x7F
    return int.from_bytes(b[i + 1:i + 1 + k], "big"), i + 1 + k


def _der_sig(sig):
    """DER SEQUENCE { INTEGER r, INTEGER s } → (r, s)"""
    if sig[0] != 0x30:
        raise ValueError("서명이 DER SEQUENCE가 아니다")
    _, i = _der_len(sig, 1)
    out = []
    for _ in range(2):
        if sig[i] != 0x02:
            raise ValueError("서명 안에 INTEGER가 없다")
        n, i = _der_len(sig, i + 1)
        out.append(int.from_bytes(sig[i:i + n], "big"))
        i += n
    return out[0], out[1]


def _pem_point(pem):
    """SubjectPublicKeyInfo PEM → 곡선 위의 점. P-256 압축 안 된 점(0x04 || X || Y)은 맨 끝 65바이트다."""
    body = "".join(l for l in pem.strip().splitlines() if not l.startswith("-----"))
    der = base64.b64decode(body)
    pt = der[-65:]
    if pt[0] != 0x04:
        raise ValueError("압축 안 된 P-256 공개 키가 아니다")
    x, y = int.from_bytes(pt[1:33], "big"), int.from_bytes(pt[33:], "big")
    if (y * y - (x * x * x + A * x + B)) % P != 0:
        raise ValueError("공개 키가 P-256 곡선 위에 없다")
    return x, y


def verify(pem, message, sig_der):
    """ECDSA_SHA_256 서명 확인. 맞으면 True."""
    try:
        q = _pem_point(pem)
        r, s = _der_sig(sig_der)
    except (ValueError, IndexError):
        return False
    if not (1 <= r < N and 1 <= s < N):
        return False
    z = int.from_bytes(hashlib.sha256(message).digest(), "big")
    w = pow(s, -1, N)
    pt = _add(_mul(z * w % N, G), _mul(r * w % N, q))
    return pt is not None and pt[0] % N == r


# ---------- 연결 시험 ----------
def _call(url, method="GET", headers=None, body=None):
    req = urllib.request.Request(url, method=method, headers=headers or {}, data=body)
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def _mark(name, ok, detail=""):
    print(f"{name}{'_OK' if ok else '_FAIL'} {detail}".rstrip(), flush=True)
    return ok


def run():
    api = os.environ["api_url"].rstrip("/")
    cid, key, pem = os.environ["customer_id"], os.environ["customer_key"], os.environ["public_key_pem"]
    auth = {"x-customer-id": cid, "x-customer-key": key}
    good = True

    code, _ = _call(f"{api}/manifest")
    good &= _mark("API_401", code == 401, f"키 없음 {code}")

    code, body = _call(f"{api}/manifest", headers=auth)
    env = None
    if code == 200:
        url = json.loads(body)["manifest_url"]
        c2, raw = _call(url)
        if c2 == 200:
            env = json.loads(raw)
        good &= _mark("MANIFEST", c2 == 200 and env.get("format") == "venfit-bundle-manifest", f"API {code}, S3 {c2}")
    else:
        good &= _mark("MANIFEST", False, f"API {code} {body[:200]!r}")

    if env:
        payload = base64.b64decode(env["payload"])
        sig = base64.b64decode(env["signature"])
        good &= _mark("SIG", verify(pem, payload, sig), f"key_id {env.get('key_id', '')}")
        bad = bytearray(payload)
        bad[-2] ^= 0x01
        good &= _mark("TAMPER_REJECT", not verify(pem, bytes(bad), sig))
    else:
        good &= _mark("SIG", False, "manifest 없음")

    first = datetime.date.today().replace(day=1)
    month = (first - datetime.timedelta(days=1)).strftime("%Y-%m")
    signal = {"business_no": "1234567890", "item_concept": "육각 볼트",
              "spec": {"axis": "나사 지름", "value": "M8"}, "evidence": "goods_received", "base_month": month}
    hdr = {**auth, "content-type": "application/json"}
    code, body = _call(f"{api}/signals", "POST", hdr,
                       json.dumps({"signals": [{**signal, "unit_price": 1000}]}, ensure_ascii=False).encode())
    good &= _mark("SIGNAL_REJECT", code == 400, f"금지 필드 {code}")
    code, body = _call(f"{api}/signals", "POST", hdr, json.dumps({"signals": [signal]}, ensure_ascii=False).encode())
    good &= _mark("SIGNAL_202", code == 202, f"{code} {body[:120].decode(errors='replace')}")
    return 0 if good else 1


if __name__ == "__main__":
    if len(sys.argv) == 5 and sys.argv[1] == "verify":
        with open(sys.argv[2], encoding="utf-8") as f:
            pem_text = f.read()
        with open(sys.argv[3], "rb") as f:
            msg = f.read()
        with open(sys.argv[4], "rb") as f:
            sig_bytes = f.read()
        ok = verify(pem_text, msg, sig_bytes)
        print("VERIFY_OK" if ok else "VERIFY_FAIL")
        sys.exit(0 if ok else 1)
    sys.exit(run())

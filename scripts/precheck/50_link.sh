#!/usr/bin/env bash
# 50. 고객사 ↔ 중앙 연결 시험. 중앙 운영 계정과 고객사 교육용 계정이 함께 떠 있는 1/12 주 첫날 돌린다(ENV=edu).
#   venfit-deploy root.yaml(NetworkPolicy)을 적용하기 전에 돌린다. 12/22 사전 점검에서는 하지 않는다.
#   고객사 파드(venfit-app)에서 중앙 배포 API GET /manifest → S3 서명 URL로 manifest 받기
#   → KMS 공개 키(ECDSA P-256)로 서명 확인(payload를 바꾸면 실패해야 통과) → 신호 POST(금지 필드 400, 정상 1건 202)
#
# 두 레포는 서로 참조하지 않는다. 중앙 값은 실행할 때 입력받는다(환경 변수, 없으면 물어본다).
#   CENTRAL_API_URL         중앙 배포 API 주소(venfit-infra-central terraform output distribution_api_url)
#   CENTRAL_CUSTOMER_ID     중앙에 등록한 고객사 ID
#   CENTRAL_CUSTOMER_KEY    고객사 키(화면에 보이지 않게 입력받는다)
#   CENTRAL_PUBLIC_KEY_PEM  서명 공개 키 PEM 파일 경로
#   LINK_ENV                (선택) 위 값을 담은 파일. 중앙 30_verify.sh가 만든 link.env를 그대로 줄 수 있다
# 값은 비밀 값 venfit-customer-a/central에 넣고 ExternalSecret precheck-central로 파드에 전달한다.
#
# 사용: AWS_PROFILE=<프로필> LINK_ENV=<중앙 레포>/precheck-results/precheck/link.env scripts/precheck/50_link.sh [--env ...] [--dry-run] [--yes]
# shellcheck source=scripts/precheck/lib.sh
source "$(dirname "$0")/lib.sh"
parse_args "$@"
confirm_account
set +e

M="${REPO_ROOT}/precheck/manifests"
CODE="${REPO_ROOT}/precheck/link/link_test.py"
SECRET_ID="${NAME_PREFIX}/central"

if [ -n "${LINK_ENV:-}" ]; then
  [ -f "$LINK_ENV" ] || { echo "LINK_ENV 파일이 없다: ${LINK_ENV}" >&2; exit 1; }
  # KEY=VALUE 줄만 읽는다(파일을 실행하지 않는다)
  while IFS='=' read -r k v; do
    case "$k" in
      CENTRAL_API_URL|CENTRAL_CUSTOMER_ID|CENTRAL_CUSTOMER_KEY|CENTRAL_PUBLIC_KEY_PEM)
        [ -n "${!k:-}" ] || printf -v "$k" '%s' "$v" ;;
    esac
  done < "$LINK_ENV"
fi
ask() { # $1 변수 이름, $2 설명, $3 숨김(1)
  if [ -n "${!1:-}" ]; then return; fi
  if [ "$DRY_RUN" -eq 1 ]; then printf -v "$1" '%s' "DRY_RUN_$1"; return; fi
  local v
  if [ "${3:-0}" -eq 1 ]; then read -r -s -p "$2: " v; echo; else read -r -p "$2: " v; fi
  printf -v "$1" '%s' "$v"
}
ask CENTRAL_API_URL "중앙 배포 API 주소"
ask CENTRAL_CUSTOMER_ID "고객사 ID"
ask CENTRAL_CUSTOMER_KEY "고객사 키(보이지 않음)" 1
ask CENTRAL_PUBLIC_KEY_PEM "서명 공개 키 PEM 파일 경로"
if [ "$DRY_RUN" -eq 0 ]; then
  case "$CENTRAL_API_URL" in https://*) ;; *) echo "중앙 주소는 https:// 로 시작해야 한다." >&2; exit 1 ;; esac
  grep -q "BEGIN PUBLIC KEY" "$CENTRAL_PUBLIC_KEY_PEM" 2>/dev/null || { echo "공개 키 PEM 파일이 아니다: ${CENTRAL_PUBLIC_KEY_PEM}" >&2; exit 1; }
fi
log "중앙 ${CENTRAL_API_URL}, 고객사 ${CENTRAL_CUSTOMER_ID}"

# ---------- 1. 비밀 값 → ExternalSecret ----------
log "1. 비밀 값 ${SECRET_ID} → Secret precheck-central"
if [ "$DRY_RUN" -eq 1 ]; then
  run aws secretsmanager put-secret-value --secret-id "$SECRET_ID" --secret-string '{"api_url":"...","customer_id":"...","customer_key":"<hidden>","public_key_pem":"..."}'
  echo "[dry-run] kubectl apply -f ${M}/external-secret.yaml (REGION=${AWS_REGION} NAME_PREFIX=${NAME_PREFIX})"
  run kubectl -n venfit-app annotate externalsecret precheck-central force-sync="<now>" --overwrite
  result "비밀 값 전달" SKIP "dry-run"
else
  json=$(CENTRAL_API_URL="$CENTRAL_API_URL" CENTRAL_CUSTOMER_ID="$CENTRAL_CUSTOMER_ID" CENTRAL_CUSTOMER_KEY="$CENTRAL_CUSTOMER_KEY" \
         "$PY" -c 'import json,os,sys; print(json.dumps({"api_url":os.environ["CENTRAL_API_URL"],"customer_id":os.environ["CENTRAL_CUSTOMER_ID"],"customer_key":os.environ["CENTRAL_CUSTOMER_KEY"],"public_key_pem":open(sys.argv[1]).read()}))' "$CENTRAL_PUBLIC_KEY_PEM")
  aws secretsmanager put-secret-value --secret-id "$SECRET_ID" --secret-string "$json" >/dev/null
  unset json
  render "$M/external-secret.yaml" "REGION=${AWS_REGION}" "NAME_PREFIX=${NAME_PREFIX}" | kubectl apply -f - >/dev/null
  kubectl -n venfit-app annotate externalsecret precheck-central force-sync="$(date +%s)" --overwrite >/dev/null
  got=""
  for _ in $(seq 1 24); do
    got=$(kubectl -n venfit-app get secret precheck-central -o jsonpath='{.data.api_url}' 2>/dev/null)
    [ -n "$got" ] && break
    sleep 5
  done
  if [ -n "$got" ]; then result "비밀 값 전달" PASS "${SECRET_ID} → Secret precheck-central(api_url 등 4개)"
  else result "비밀 값 전달" FAIL "kubectl -n venfit-app describe externalsecret precheck-central"; fi
fi

# ---------- 2. 연결 시험 파드 ----------
log "2. 연결 시험 파드 precheck-link (venfit-app)"
if [ "$DRY_RUN" -eq 1 ]; then
  run kubectl -n venfit-app create configmap precheck-link --from-file="link_test.py=${CODE}"
  echo "[dry-run] kubectl apply -f ${M}/link-test.yaml"
  run kubectl -n venfit-app wait pod/precheck-link --for=jsonpath='{.status.phase}'=Succeeded --timeout=180s
  for n in "중앙 API 인증(키 없음 401)" "manifest 받기(서명 URL)" "서명 검증(공개 키)" "바꾼 payload 거부" "신호 금지 필드 거부" "신호 1건 202"; do result "$n" SKIP "dry-run"; done
else
  kubectl -n venfit-app delete pod precheck-link --ignore-not-found >/dev/null
  kubectl -n venfit-app create configmap precheck-link --from-file="link_test.py=${CODE}" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl apply -f "$M/link-test.yaml" >/dev/null
  for _ in $(seq 1 36); do
    ph=$(kubectl -n venfit-app get pod precheck-link -o jsonpath='{.status.phase}' 2>/dev/null)
    case "$ph" in Succeeded|Failed) break ;; esac
    sleep 5
  done
  out=$(kubectl -n venfit-app logs precheck-link 2>&1)
  printf '%s\n' "$out" > "${RESULTS_DIR}/link.txt"
  mark() { # $1 표시, $2 항목, $3 FAIL 때 볼 곳
    local line
    line=$(grep -m1 "^$1_" <<< "$out")
    case "$line" in "$1_OK"*) result "$2" PASS "${line#"$1"_OK}" ;; *) result "$2" FAIL "${line:-표시 없음} ($3)" ;; esac
  }
  mark API_401 "중앙 API 인증(키 없음 401)" "파드 → 인터넷(NAT), 중앙 주소"
  mark MANIFEST "manifest 받기(서명 URL)" "고객사 키·ID, 중앙 30_verify가 manifest를 올렸는지"
  mark SIG "서명 검증(공개 키)" "공개 키 PEM이 중앙 서명 키의 것인지"
  mark TAMPER_REJECT "바꾼 payload 거부" "검증기"
  mark SIGNAL_REJECT "신호 금지 필드 거부" "중앙 배포 API"
  mark SIGNAL_202 "신호 1건 202" "중앙 배포 API, signals/ 쓰기 권한"
  log "파드 출력: ${RESULTS_DIR}/link.txt"
  kubectl -n venfit-app delete pod precheck-link --ignore-not-found >/dev/null
  kubectl -n venfit-app delete configmap precheck-link --ignore-not-found >/dev/null
fi

write_results "link.md"
[ "$FAILS" -eq 0 ] || { log "FAIL ${FAILS}개. docs/precheck.md \"FAIL이 나면\"을 본다."; exit 1; }
log "다음: 비밀 값 ${SECRET_ID}에 실제 값을 넣는다(runbook 4)."

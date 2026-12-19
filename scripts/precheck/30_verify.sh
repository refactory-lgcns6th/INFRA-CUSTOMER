#!/usr/bin/env bash
# 30. docs/precheck.md 2~6번을 확인한다. 항목마다 PASS/FAIL을 표로 출력하고 precheck-results/<환경>/verify.md 에 남긴다.
#
#   2. 노드 수·영역 분포·AMI·구매 방식, 애드온 상태
#   3. IRSA: 비밀 값 가져오기(External Secrets), Bedrock Haiku 호출 1회, 허용 안 한 모델 거부
#   4. 내부 ALB, VPN 터널, 시연 EC2 -> 내부 ALB(SSM Run Command), ERP 어댑터 자리 -> 시연 ERP
#      VPN이 꺼져 있으면(enable_vpn = false, 12/22 계정) VPN을 지나는 세 항목은 SKIP하고 시연 EC2 안에서 ERP 2종만 본다
#      네트워크 정책(VPC CNI)이 들어오는 방향·나가는 방향을 실제로 막는지(시험 네임스페이스 precheck-netpol)
#   5. Jenkins 컨트롤러, ECR 푸시(Jenkins 에이전트 서비스 계정), BuildKit rootless 빌드(AWS 권한 없음), Argo CD로 테스트 앱 배포
#   4b. Aurora writer·reader 주소 접속(3개 영역), Elasticsearch 3노드 green·영역 분산, Kibana, Valkey PING·쓰기·만료
#   6. 스케줄 수동 실행(노드 0 -> 6, Aurora 클러스터·시연 EC2 중지 -> 시작), CloudTrail 기록, 예산
#
# 시험 매니페스트: precheck/manifests (공개 이미지만). 6번은 노드·Aurora를 내렸다 올리므로 30분 넘게 걸린다.
# 6번만 건너뛰려면 SKIP_SCHEDULE=1.
#
# 사용: AWS_PROFILE=<프로필> scripts/precheck/30_verify.sh [--env precheck|edu] [--dry-run] [--yes]
# shellcheck source=scripts/precheck/lib.sh
source "$(dirname "$0")/lib.sh"
parse_args "$@"
confirm_account
set +e   # 검사는 하나가 실패해도 끝까지 본다

M="${REPO_ROOT}/precheck/manifests"
NS_WAIT="${NS_WAIT:-300s}"

# 매니페스트를 자리 값으로 바꿔 적용한다
apply_tmpl() { # $1 파일, 나머지 이름=값
  local f="$1"; shift
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "[dry-run] kubectl apply -f ${f} ($*)"
  else
    render "$f" "$@" | kubectl apply -f -
  fi
}

# 파드가 끝날 때까지 기다리고 로그를 돌려준다
pod_logs() { # $1 네임스페이스, $2 파드, $3 컨테이너(선택)
  if [ "$DRY_RUN" -eq 1 ]; then echo "[dry-run] kubectl -n $1 wait pod/$2 && kubectl -n $1 logs $2" >&2; echo "DRY_RUN"; return; fi
  kubectl -n "$1" wait --for=jsonpath='{.status.phase}'=Succeeded "pod/$2" --timeout="$NS_WAIT" >/dev/null 2>&1 \
    || kubectl -n "$1" wait --for=jsonpath='{.status.phase}'=Failed "pod/$2" --timeout=5s >/dev/null 2>&1
  kubectl -n "$1" logs "$2" ${3:+-c "$3"} 2>&1
}

dry_skip() { # dry-run이면 SKIP 기록 후 0
  if [ "$DRY_RUN" -eq 1 ]; then result "$1" SKIP "dry-run"; return 0; fi
  return 1
}

CLUSTER=$(tf_out cluster_name)
REGION="$AWS_REGION"
run aws eks update-kubeconfig --name "$CLUSTER" --region "$REGION"

# ---------- 2. 노드·애드온 ----------
log "2. 노드·애드온"
if ! dry_skip "노드 6대·영역 분포"; then
  kubectl get nodes -o json > "${RESULTS_DIR}/nodes.json"
  summary=$("$PY" - "${RESULTS_DIR}/nodes.json" <<'PYEOF'
import json, sys, collections
items = json.load(open(sys.argv[1]))["items"]
z = collections.Counter(n["metadata"]["labels"].get("topology.kubernetes.io/zone", "?") for n in items)
cap = collections.Counter(n["metadata"]["labels"].get("eks.amazonaws.com/capacityType", "?") for n in items)
os_ = collections.Counter(n["status"]["nodeInfo"]["osImage"] for n in items)
ready = sum(1 for n in items for c in n["status"]["conditions"] if c["type"] == "Ready" and c["status"] == "True")
print(len(items), ready, dict(z), dict(cap), dict(os_), sep="|")
PYEOF
)
  IFS='|' read -r n ready zones caps oses <<< "$summary"
  if [ "$n" = "6" ] && [ "$ready" = "6" ]; then result "노드 수" PASS "6대 Ready"; else result "노드 수" FAIL "${n}대, Ready ${ready}"; fi
  if "$PY" -c "import ast,sys; z=ast.literal_eval(sys.argv[1]); sys.exit(0 if len(z)==3 and set(z.values())=={2} else 1)" "$zones"; then
    result "영역 분포" PASS "$zones"; else result "영역 분포" FAIL "$zones (영역마다 2대가 아니다)"; fi
  case "$oses" in *"Amazon Linux 2023"*) result "노드 AMI" PASS "$oses" ;; *) result "노드 AMI" FAIL "$oses" ;; esac
  result "구매 방식" PASS "$caps (envs/${ENV_NAME}.tfvars node_capacity_type과 같은지 본다)"
fi

if ! dry_skip "EKS 애드온"; then
  bad_addons=""
  for a in $(aws eks list-addons --cluster-name "$CLUSTER" --query 'addons[]' --output text); do
    st=$(aws eks describe-addon --cluster-name "$CLUSTER" --addon-name "$a" --query 'addon.status' --output text)
    [ "$st" = "ACTIVE" ] || bad_addons="${bad_addons} ${a}=${st}"
  done
  if [ -z "$bad_addons" ]; then result "EKS 애드온" PASS "모두 ACTIVE"; else result "EKS 애드온" FAIL "$bad_addons"; fi
  for d in kube-system/aws-load-balancer-controller external-secrets/external-secrets argocd/argo-cd-argocd-server; do
    if kubectl -n "${d%%/*}" rollout status "deploy/${d#*/}" --timeout=120s >/dev/null 2>&1; then result "배포 ${d}" PASS "준비됨"
    else result "배포 ${d}" FAIL "준비 안 됨: kubectl -n ${d%%/*} describe deploy ${d#*/}"; fi
  done
  if kubectl -n cicd rollout status statefulset/jenkins --timeout=300s >/dev/null 2>&1; then result "Jenkins 컨트롤러" PASS "준비됨"
  else result "Jenkins 컨트롤러" FAIL "kubectl -n cicd describe pod jenkins-0 (볼륨 영역, 이미지 받기)"; fi
fi

# ---------- 3. IRSA ----------
log "3. IRSA"
AGENT_ROLE=$(tf_out_key irsa_role_arns agent)
APP_READER=$(tf_out_key secret_reader_role_arns venfit-app)
HAIKU_PROFILE=$(tf_out_key bedrock_app_profile_arns anthropic.claude-haiku-5-5)
apply_tmpl "$M/namespaces.yaml" "AGENT_ROLE_ARN=${AGENT_ROLE}" "SECRET_READER_APP_ROLE_ARN=${APP_READER}"

# 비밀 값 central에 시험 값이 없으면 넣는다(값이 이미 있으면 건드리지 않는다)
if [ "$DRY_RUN" -eq 1 ]; then
  run aws secretsmanager put-secret-value --secret-id "${NAME_PREFIX}/central" --secret-string '{"precheck":"1"}'
elif ! aws secretsmanager get-secret-value --secret-id "${NAME_PREFIX}/central" >/dev/null 2>&1; then
  aws secretsmanager put-secret-value --secret-id "${NAME_PREFIX}/central" --secret-string '{"precheck":"1"}' >/dev/null
fi
apply_tmpl "$M/external-secret.yaml" "REGION=${REGION}" "NAME_PREFIX=${NAME_PREFIX}"
if ! dry_skip "External Secrets"; then
  if kubectl -n venfit-app wait externalsecret/precheck-central --for=condition=Ready --timeout=120s >/dev/null 2>&1 \
     && kubectl -n venfit-app get secret precheck-central >/dev/null 2>&1; then
    result "External Secrets(secret-reader)" PASS "Secret precheck-central 생성"
  else result "External Secrets(secret-reader)" FAIL "kubectl -n venfit-app describe externalsecret precheck-central"; fi
fi

apply_tmpl "$M/bedrock-test.yaml" "REGION=${REGION}" "BEDROCK_PROFILE_ARN=${HAIKU_PROFILE}"
if ! dry_skip "Bedrock"; then
  out=$(pod_logs venfit-agent precheck-bedrock)
  echo "$out" > "${RESULTS_DIR}/bedrock.log"
  case "$out" in *ALLOWED_OK*) result "Bedrock Haiku 호출" PASS "에이전트 역할로 1회" ;; *) result "Bedrock Haiku 호출" FAIL "${RESULTS_DIR}/bedrock.log (모델 사용 신청, IAM)" ;; esac
  case "$out" in *DENIED_OK*) result "허용 안 한 모델 거부" PASS "Sonnet 5.5 AccessDenied" ;; *) result "허용 안 한 모델 거부" FAIL "${RESULTS_DIR}/bedrock.log" ;; esac
fi

# ---------- 4. 네트워크 ----------
log "4. 네트워크"
VPN_ID=$(tf_out vpn_connection_id 2>/dev/null)
VPN_OFF=0
[ -z "$VPN_ID" ] && VPN_OFF=1
NO_VPN="VPN 꺼짐(enable_vpn = false). 1/12 교육용 계정에서 확인"

# VPN 너머 시험이 실패하면 시연 EC2에서 원인을 모은다(지우고 나면 볼 수 없다. 12/19에는 원인을 못 남김)
demo_diag() {
  [ "$DRY_RUN" -eq 0 ] || return 0
  local id cid out="${RESULTS_DIR}/demo-onprem-diag.log"
  id=$(tf_out demo_onprem_instance_id 2>/dev/null); [ -n "$id" ] || return 0
  [ -s "$out" ] && return 0
  cid=$(aws ssm send-command --instance-ids "$id" --document-name AWS-RunShellScript \
        --parameters 'commands=["ipsec statusall 2>&1 | tail -40","ip xfrm policy","ip xfrm state | grep -E \"^src|proto\"","ip route show table 220","sysctl net.ipv4.ip_forward","docker ps --format \"{{.Names}} {{.Status}} {{.Ports}}\"","ss -ltn","tail -40 /var/log/venfit-demo-onprem.log"]' \
        --query 'Command.CommandId' --output text 2>/dev/null) || return 0
  sleep 15
  aws ssm get-command-invocation --command-id "$cid" --instance-id "$id" \
    --query '[StandardOutputContent, StandardErrorContent]' --output text > "$out" 2>&1 || true
  log "시연 EC2 진단: ${out}"
}
if [ "$VPN_OFF" -eq 1 ]; then result "VPN 터널" SKIP "$NO_VPN"
elif ! dry_skip "VPN 터널"; then
  up=$(aws ec2 describe-vpn-connections --vpn-connection-ids "$VPN_ID" --query "length(VpnConnections[0].VgwTelemetry[?Status=='UP'])" --output text)
  # 시연 strongSwan은 터널 1만 켜고 터널 2는 대기(auto=add)라 1개 UP이 정상이다(12/19 사전 점검에서 FAIL로 잘못 나옴)
  if [ "$up" = "2" ]; then result "VPN 터널" PASS "2개 UP"
  elif [ "$up" = "1" ]; then result "VPN 터널" PASS "1개 UP(시연 strongSwan은 터널 1만 쓰고 터널 2는 대기)"
  else result "VPN 터널" FAIL "UP ${up:-0}개: 시연 EC2가 켜져 있는지, /var/log/venfit-demo-onprem.log"; fi
fi

DODAM=$(tf_out_key demo_onprem_endpoints dodam_erp)
VDF=$(tf_out_key demo_onprem_endpoints vdf_erp)
if [ "$VPN_OFF" -eq 1 ]; then result "venfit-erp -> 시연 ERP 2종" SKIP "$NO_VPN"
else apply_tmpl "$M/erp-reach.yaml" "DODAM_ERP_URL=${DODAM}" "VDF_ERP_URL=${VDF}"; fi
if [ "$VPN_OFF" -eq 0 ] && ! dry_skip "ERP 어댑터 -> 시연 ERP"; then
  out=$(pod_logs venfit-erp precheck-erp-reach)
  if [ "$(grep -c REACH_OK <<< "$out")" = "2" ]; then result "venfit-erp -> 시연 ERP 2종" PASS "VPN 너머 응답"
  else result "venfit-erp -> 시연 ERP 2종" FAIL "$(tr '\n' ' ' <<< "$out") (진단: ${RESULTS_DIR}/demo-onprem-diag.log)"; demo_diag; fi
fi

# 네트워크 정책(VPC CNI): 시험 네임스페이스에서 허용한 파드만 들어오고, 나가는 방향 거부가 먹는지
apply_tmpl "$M/network-policy.yaml"
if ! dry_skip "네트워크 정책"; then
  np_ok_log=$(pod_logs precheck-netpol netpol-allowed)
  np_in_log=$(pod_logs precheck-netpol netpol-blocked)
  np_out_log=$(pod_logs precheck-netpol netpol-egress-denied)
  printf 'allowed: %s\nblocked: %s\negress-denied: %s\n' "$np_ok_log" "$np_in_log" "$np_out_log" > "${RESULTS_DIR}/netpol.log"
  # 판정은 마지막 줄만 본다(wget 시간 초과 문구가 앞에 찍힌다. 12/19 사전 점검에서 막혔는데 FAIL로 나옴)
  np_ok=$(tail -n1 <<< "$np_ok_log"); np_in=$(tail -n1 <<< "$np_in_log"); np_out=$(tail -n1 <<< "$np_out_log")
  if [ "$np_ok" != "REACHED" ]; then
    result "네트워크 정책(들어오는 방향)" FAIL "허용한 파드도 못 닿음(${np_ok:-출력 없음}): kubectl -n precheck-netpol describe pod netpol-server"
    result "네트워크 정책(나가는 방향)" FAIL "기준 파드가 못 닿아 판단 못 함"
  else
    if [ "$np_in" = "BLOCKED" ]; then result "네트워크 정책(들어오는 방향)" PASS "허용 파드만 닿음, 라벨 없는 파드 막힘"
    else result "네트워크 정책(들어오는 방향)" FAIL "라벨 없는 파드가 닿음: kubectl -n kube-system get ds aws-node -o yaml | grep -i network-policy"; fi
    if [ "$np_out" = "BLOCKED" ]; then result "네트워크 정책(나가는 방향)" PASS "DNS만 연 파드가 서버에 못 닿음"
    else result "네트워크 정책(나가는 방향)" FAIL "나가는 방향 거부가 안 먹음: ${RESULTS_DIR}/netpol.log"; fi
  fi
fi

# ---------- 4b. DB·검색 ----------
log "4b. Aurora·Elasticsearch·Valkey"
DB_WRITER=$(tf_out db_endpoint)
DB_READER=$(tf_out db_reader_endpoint)
apply_tmpl "${M}/db-reach.yaml" "DB_WRITER=${DB_WRITER}" "DB_READER=${DB_READER}"
out=$(pod_logs venfit-app precheck-db-reach)
if ! dry_skip "Aurora writer·reader 접속"; then
  if [ "$(grep -c DB_OK <<< "$out")" = "2" ]; then result "Aurora writer·reader 접속" PASS "두 주소 모두 accepting connections"
  else result "Aurora writer·reader 접속" FAIL "$(tr '\n' ' ' <<< "$out") (DB 보안 그룹, 클러스터 상태)"; fi
  azs=$(aws rds describe-db-instances --filters "Name=db-cluster-id,Values=${NAME_PREFIX}-db" \
        --query 'DBInstances[].[AvailabilityZone]' --output text | sort | uniq | tr '\n' ' ')
  writer=$(aws rds describe-db-clusters --db-cluster-identifier "${NAME_PREFIX}-db" \
        --query 'DBClusters[0].DBClusterMembers[?IsClusterWriter].DBInstanceIdentifier' --output text)
  if [ "$(wc -w <<< "$azs")" = "3" ]; then result "Aurora 3개 영역" PASS "${azs}(writer ${writer})"
  else result "Aurora 3개 영역" FAIL "영역 ${azs:-없음}: aws rds describe-db-clusters"; fi
fi

apply_tmpl "${M}/elastic.yaml"
if ! dry_skip "Elasticsearch 3노드"; then
  for _ in $(seq 1 40); do
    h=$(kubectl -n observability get elasticsearch precheck-es -o jsonpath='{.status.health}' 2>/dev/null)
    [ "$h" = "green" ] && break; sleep 15
  done
  es_zones=$(kubectl -n observability get pods -l elasticsearch.k8s.elastic.co/cluster-name=precheck-es \
             -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' \
             | xargs -r -I{} kubectl get node {} -o jsonpath='{.metadata.labels.topology\.kubernetes\.io/zone}{" "}' | tr ' ' '\n' | sort -u | tr '\n' ' ')
  if [ "$h" = "green" ] && [ "$(wc -w <<< "$es_zones")" = "3" ]; then result "Elasticsearch 3노드" PASS "green, 영역 ${es_zones}"
  else result "Elasticsearch 3노드" FAIL "상태 ${h:-없음}, 영역 ${es_zones:-없음}: kubectl -n observability describe elasticsearch precheck-es (메모리, gp3 볼륨)"; fi
  for _ in $(seq 1 20); do
    kh=$(kubectl -n observability get kibana precheck-kb -o jsonpath='{.status.health}' 2>/dev/null)
    [ "$kh" = "green" ] && break; sleep 15
  done
  if [ "$kh" = "green" ]; then result "Kibana" PASS "green"
  else result "Kibana" FAIL "상태 ${kh:-없음}: kubectl -n observability describe kibana precheck-kb"; fi
fi

# Valkey(Redis 대체): 클러스터 안 서비스로 PING, 쓰기·읽기, 만료(TTL)
apply_tmpl "${M}/valkey.yaml"
out=$(pod_logs venfit-agent precheck-valkey-check)
if ! dry_skip "Valkey"; then
  if [ "$(grep -cE 'VALKEY_(PING|RW|TTL)_OK' <<< "$out")" = "3" ]; then result "Valkey" PASS "PING, 쓰기·읽기, 2초 만료"
  else result "Valkey" FAIL "$(tr '\n' ' ' <<< "$out"): kubectl -n venfit-agent describe pod precheck-valkey (이미지 받기)"; fi
fi

# ---------- 5. 배포 경로 ----------
log "5. 배포 경로"
REG="${ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com"
IMAGE="${REG}/${NAME_PREFIX}/backend:precheck-$(date +%Y%m%d%H%M%S)"
apply_tmpl "$M/ecr-push.yaml" "REGION=${REGION}" "ECR_REGISTRY=${REG}" "ECR_IMAGE=${IMAGE}"
if ! dry_skip "ECR 푸시"; then
  out=$(pod_logs cicd precheck-ecr-push push)
  echo "$out" > "${RESULTS_DIR}/ecr-push.log"
  if aws ecr describe-images --repository-name "${NAME_PREFIX}/backend" --image-ids "imageTag=${IMAGE##*:}" >/dev/null 2>&1; then
    result "ECR 푸시(jenkins-push IRSA)" PASS "${IMAGE##*/}"
  else result "ECR 푸시(jenkins-push IRSA)" FAIL "${RESULTS_DIR}/ecr-push.log, kubectl -n cicd logs precheck-ecr-push -c login"; fi
fi

# Jenkins 빌드 파드 틀(venfit-build)과 같은 방식: AWS 권한 없이 BuildKit rootless로 빌드해 이미지 파일로만 만든다.
# 푸시는 푸시 파드(venfit-push)가 한다. 그 권한은 위 ECR 푸시 시험이 확인한다.
apply_tmpl "$M/build.yaml"
if ! dry_skip "BuildKit 빌드"; then
  out=$(pod_logs cicd precheck-build build)
  echo "$out" > "${RESULTS_DIR}/build.log"
  if grep -q '^BUILD_OK$' <<<"$out"; then
    result "BuildKit rootless 빌드(권한 없음)" PASS "precheck-build"
  else result "BuildKit rootless 빌드(권한 없음)" FAIL "${RESULTS_DIR}/build.log (docs/precheck.md \"FAIL이 나면\")"; fi
fi

apply_tmpl "$M/argocd-application.yaml" "ECR_IMAGE=${IMAGE}"
ALB=""
if ! dry_skip "Argo CD 배포"; then
  for _ in $(seq 1 30); do
    h=$(kubectl -n argocd get application precheck-app -o jsonpath='{.status.health.status}' 2>/dev/null)
    [ "$h" = "Healthy" ] && break; sleep 10
  done
  if [ "$h" = "Healthy" ]; then result "Argo CD 테스트 앱" PASS "Healthy (ECR 이미지)"
  else result "Argo CD 테스트 앱" FAIL "상태 ${h:-없음}: kubectl -n argocd describe application precheck-app"; fi
  for _ in $(seq 1 30); do
    ALB=$(kubectl -n precheck-app get ingress precheck-app -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null)
    [ -n "$ALB" ] && break; sleep 10
  done
  scheme=$(aws elbv2 describe-load-balancers --query "LoadBalancers[?DNSName=='${ALB}'].Scheme | [0]" --output text 2>/dev/null)
  if [ "$scheme" = "internal" ]; then result "내부 ALB" PASS "$ALB"
  else result "내부 ALB" FAIL "Ingress 주소 ${ALB:-없음}, scheme ${scheme}: kubectl -n kube-system logs deploy/aws-load-balancer-controller"; fi
fi

DEMO_ID=$(tf_out demo_onprem_instance_id)
if ! dry_skip "시연 EC2 -> 내부 ALB"; then
  if [ "$VPN_OFF" -eq 1 ]; then
    result "시연 EC2 -> VPN -> 내부 ALB" SKIP "$NO_VPN"
    # 대신 시연 EC2 안에서 ERP 2종이 응답하는지 본다(첫 부팅 빌드에 10분쯤)
    cid=$(aws ssm send-command --instance-ids "$DEMO_ID" --document-name AWS-RunShellScript \
          --parameters "commands=[\"for u in ${DODAM}/ ${VDF}/; do curl -s -o /dev/null -w '%{http_code} ' --max-time 10 \$u; done\"]" \
          --query 'Command.CommandId' --output text)
    sleep 15
    codes=$(aws ssm get-command-invocation --command-id "$cid" --instance-id "$DEMO_ID" --query 'StandardOutputContent' --output text 2>/dev/null)
    if [ "$(grep -oE '[1-5][0-9]{2}' <<< "$codes" | wc -l)" -eq 2 ]; then result "시연 EC2 안 ERP 2종" PASS "응답 ${codes}"
    else result "시연 EC2 안 ERP 2종" FAIL "응답 ${codes:-없음}: 시연 EC2 docker ps, /var/log/venfit-demo-onprem.log"; fi
  else
    cid=$(aws ssm send-command --instance-ids "$DEMO_ID" --document-name AWS-RunShellScript \
          --parameters "commands=[\"curl -s -o /dev/null -w %{http_code} --max-time 10 http://${ALB}/\"]" \
          --query 'Command.CommandId' --output text)
    sleep 15
    code=$(aws ssm get-command-invocation --command-id "$cid" --instance-id "$DEMO_ID" --query 'StandardOutputContent' --output text 2>/dev/null)
    if [ "$code" = "200" ]; then result "시연 EC2 -> VPN -> 내부 ALB" PASS "HTTP 200"
    else result "시연 EC2 -> VPN -> 내부 ALB" FAIL "응답 ${code:-없음} (진단: ${RESULTS_DIR}/demo-onprem-diag.log)"; demo_diag; fi
  fi
  ping=$(aws ssm describe-instance-information --filters "Key=InstanceIds,Values=${DEMO_ID}" --query 'InstanceInformationList[0].PingStatus' --output text)
  if [ "$ping" = "Online" ]; then
    result "SSM 접속(포트 포워딩 전제)" PASS "시연 EC2 Online"
  else result "SSM 접속(포트 포워딩 전제)" FAIL "SSM 에이전트·인스턴스 역할"; fi
fi

# ---------- 6. 운영 ----------
log "6. 운영"
if ! dry_skip "CloudTrail"; then
  me=$(aws sts get-caller-identity --query Arn --output text)
  cnt=$(aws cloudtrail lookup-events --max-results 5 --lookup-attributes "AttributeKey=Username,AttributeValue=${me##*/}" --query 'length(Events)' --output text 2>/dev/null)
  if [ "${cnt:-0}" -gt 0 ]; then result "CloudTrail 기록" PASS "내 호출 ${cnt}건 이상"; else result "CloudTrail 기록" FAIL "lookup-events 0건(15분쯤 늦을 수 있다)"; fi
  if aws budgets describe-budget --account-id "$ACCOUNT_ID" --budget-name "${NAME_PREFIX}-monthly" >/dev/null 2>&1; then
    result "예산" PASS "${NAME_PREFIX}-monthly 있음(알림 메일은 budget_emails로 확인)"
  else result "예산" FAIL "예산이 없다"; fi
fi

ASG=$(tf_out node_asg_name)
DB=$(tf_out db_cluster_identifier)
if [ "${SKIP_SCHEDULE:-0}" = "1" ]; then
  result "스케줄 수동 실행" SKIP "SKIP_SCHEDULE=1"
else
  log "스케줄과 같은 동작을 손으로: 노드 0 -> 6, Aurora 클러스터·시연 EC2 중지 -> 시작 (30분 넘게 걸린다)"
  confirm "노드를 0대로 내리고 Aurora 클러스터·시연 EC2를 멈췄다가 다시 켠다."
  run aws autoscaling set-desired-capacity --auto-scaling-group-name "$ASG" --desired-capacity 0
  run aws rds stop-db-cluster --db-cluster-identifier "$DB"
  run aws ec2 stop-instances --instance-ids "$DEMO_ID"
  if ! dry_skip "스케줄 수동 실행"; then
    for _ in $(seq 1 90); do
      [ "$(aws rds describe-db-clusters --db-cluster-identifier "$DB" --query 'DBClusters[0].Status' --output text)" = "stopped" ] && break
      sleep 30
    done
    aws ec2 wait instance-stopped --instance-ids "$DEMO_ID"
    aws rds start-db-cluster --db-cluster-identifier "$DB" >/dev/null
    aws ec2 start-instances --instance-ids "$DEMO_ID" >/dev/null
    aws autoscaling set-desired-capacity --auto-scaling-group-name "$ASG" --desired-capacity 6
    for _ in $(seq 1 60); do
      [ "$(aws rds describe-db-clusters --db-cluster-identifier "$DB" --query 'DBClusters[0].Status' --output text)" = "available" ] && break
      sleep 30
    done
    aws rds wait db-instance-available --filters "Name=db-cluster-id,Values=${DB}"
    aws ec2 wait instance-running --instance-ids "$DEMO_ID"
    for _ in $(seq 1 40); do
      r=$(kubectl get nodes --no-headers 2>/dev/null | grep -c ' Ready')
      [ "$r" = "6" ] && break; sleep 30
    done
    if [ "$r" = "6" ]; then result "스케줄 수동 실행" PASS "노드 0->6, Aurora·시연 EC2 중지->시작"
    else result "스케줄 수동 실행" FAIL "Ready 노드 ${r}대"; fi
  fi
fi

write_results "verify.md"
[ "$FAILS" -eq 0 ] || { log "FAIL ${FAILS}개. docs/precheck.md \"FAIL이 나면\"을 본다."; exit 1; }

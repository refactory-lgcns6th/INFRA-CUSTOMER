#!/usr/bin/env bash
# 40. (선택) 장애 전환 시험: 한 영역 노드 비우기 + RDS 강제 전환 -> 서비스 응답 확인 -> 되돌리기
# 테스트 앱(30_verify.sh가 배포)이 남아 있어야 한다. 응답은 시연 EC2에서 내부 ALB로 SSM Run Command로 본다.
#
# 환경 변수: ZONE(비울 영역, 기본 ap-northeast-2a)
# 사용: AWS_PROFILE=<프로필> scripts/precheck/40_failover.sh [--env precheck|edu] [--dry-run] [--yes]
# shellcheck source=scripts/precheck/lib.sh
source "$(dirname "$0")/lib.sh"
parse_args "$@"
confirm_account
set +e

ZONE="${ZONE:-${AWS_REGION}a}"
DB=$(tf_out db_instance_identifier)
DEMO_ID=$(tf_out demo_onprem_instance_id)

probe() { # 시연 EC2 -> 내부 ALB HTTP 코드
  local alb cid
  if [ "$DRY_RUN" -eq 1 ]; then echo "[dry-run] aws ssm send-command ... curl http://<내부 ALB>/" >&2; echo "DRY_RUN"; return; fi
  alb=$(kubectl -n precheck-app get ingress precheck-app -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
  cid=$(aws ssm send-command --instance-ids "$DEMO_ID" --document-name AWS-RunShellScript \
        --parameters "commands=[\"curl -s -o /dev/null -w %{http_code} --max-time 10 http://${alb}/\"]" \
        --query 'Command.CommandId' --output text)
  sleep 15
  aws ssm get-command-invocation --command-id "$cid" --instance-id "$DEMO_ID" --query 'StandardOutputContent' --output text
}

confirm "${ZONE} 노드를 비우고 RDS를 대기 DB로 강제 전환한다."

nodes=$(query kubectl get nodes -l "topology.kubernetes.io/zone=${ZONE}" -o name)
log "비울 노드: ${nodes}"
t0=$(date +%s)
for n in $nodes; do
  run kubectl drain "$n" --ignore-daemonsets --delete-emptydir-data --timeout=300s
done
log "노드 비우기 걸린 시간: $(( $(date +%s) - t0 ))초"

run aws rds reboot-db-instance --db-instance-identifier "$DB" --force-failover
t1=$(date +%s)
if [ "$DRY_RUN" -eq 0 ]; then
  sleep 60
  aws rds wait db-instance-available --db-instance-identifier "$DB"
fi
log "RDS 전환 걸린 시간: $(( $(date +%s) - t1 ))초"

if ! [ "$DRY_RUN" -eq 1 ]; then
  code=$(probe)
  if [ "$code" = "200" ]; then result "남은 영역으로 서비스" PASS "HTTP 200 (${ZONE} 비움, RDS 전환 뒤)"
  else result "남은 영역으로 서비스" FAIL "응답 ${code:-없음}: kubectl get pods -A -o wide | grep -v Running"; fi
  az=$(aws rds describe-db-instances --db-instance-identifier "$DB" --query 'DBInstances[0].AvailabilityZone' --output text)
  result "RDS 주 영역" PASS "지금 ${az}"
else
  result "장애 전환" SKIP "dry-run"
fi

for n in $nodes; do
  run kubectl uncordon "$n"
done
write_results "failover.md"

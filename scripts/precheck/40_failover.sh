#!/usr/bin/env bash
# 40. (선택) 장애 전환 시험: 한 영역 노드 비우기 + Aurora writer 전환(failover-db-cluster) -> 서비스 응답 확인 -> 되돌리기
# reader(b)가 writer로 승격한다. 앱은 writer 주소(클러스터 주소)를 그대로 쓰면 되고, 몇 초 끊긴 뒤 다시 붙어야 한다.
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
DB=$(tf_out db_cluster_identifier)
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

confirm "${ZONE} 노드를 비우고 Aurora writer를 reader로 전환한다."

nodes=$(query kubectl get nodes -l "topology.kubernetes.io/zone=${ZONE}" -o name)
log "비울 노드: ${nodes}"
t0=$(date +%s)
for n in $nodes; do
  run kubectl drain "$n" --ignore-daemonsets --delete-emptydir-data --timeout=300s
done
log "노드 비우기 걸린 시간: $(( $(date +%s) - t0 ))초"

writer_of() { aws rds describe-db-clusters --db-cluster-identifier "$DB" --query 'DBClusters[0].DBClusterMembers[?IsClusterWriter].DBInstanceIdentifier' --output text; }
before=$(query writer_of)
run aws rds failover-db-cluster --db-cluster-identifier "$DB"
t1=$(date +%s)
if [ "$DRY_RUN" -eq 0 ]; then
  for _ in $(seq 1 40); do
    w=$(writer_of)
    st=$(aws rds describe-db-clusters --db-cluster-identifier "$DB" --query 'DBClusters[0].Status' --output text)
    [ -n "$w" ] && [ "$w" != "$before" ] && [ "$st" = "available" ] && break
    sleep 5
  done
fi
log "Aurora 전환 걸린 시간: $(( $(date +%s) - t1 ))초 (writer ${before} -> ${w:-?})"

if ! [ "$DRY_RUN" -eq 1 ]; then
  code=$(probe)
  if [ "$code" = "200" ]; then result "남은 영역으로 서비스" PASS "HTTP 200 (${ZONE} 비움, Aurora 전환 뒤)"
  else result "남은 영역으로 서비스" FAIL "응답 ${code:-없음}: kubectl get pods -A -o wide | grep -v Running"; fi
  az=$(aws rds describe-db-instances --db-instance-identifier "$(writer_of)" --query 'DBInstances[0].AvailabilityZone' --output text)
  if [ "$(writer_of)" != "$before" ]; then result "Aurora writer 전환" PASS "writer ${before} -> $(writer_of) (${az})"
  else result "Aurora writer 전환" FAIL "writer가 그대로 ${before}"; fi
else
  result "장애 전환" SKIP "dry-run"
fi

for n in $nodes; do
  run kubectl uncordon "$n"
done
write_results "failover.md"

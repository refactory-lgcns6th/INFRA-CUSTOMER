#!/usr/bin/env bash
# 90. 지우기. 쿠버네티스가 만든 로드 밸런서·볼륨을 먼저 지우고(Ingress·PVC 삭제 후 대기) terraform destroy.
# 순서를 틀리면 ALB·ENI·EBS가 남아 VPC·서브넷이 지워지지 않는다.
# 맨 먼저 Backup 보관소 잠금을 확인한다. 잠금이 있으면 보관 기간(7일) 안 복구 지점을 지울 수 없어 destroy가 보관소에서 멈춘다.
#   - governance(기본): 확인 질문 뒤 잠금 설정만 먼저 지운다(terraform destroy -target, DeleteBackupVaultLockConfiguration).
#   - 되돌릴 수 없는 잠금(compliance, 잠금 날짜가 지남): 멈춘다. 누구도 풀 수 없다(README "지우기").
#
# envs/<환경>.tfvars에 지우기 값이 들어 있어야 한다(사전 점검 예시는 이미 들어 있다):
#   db_deletion_protection = false, force_destroy_data = true, db_skip_final_snapshot = true(사전 점검)
# 교육용 계정(1/23)은 먼저 이 값으로 바꿔 PR·apply 한 뒤 돌린다.
#
# 사용: AWS_PROFILE=<프로필> scripts/precheck/90_destroy.sh [--env precheck|edu] [--dry-run] [--yes]
# shellcheck source=scripts/precheck/lib.sh
source "$(dirname "$0")/lib.sh"
parse_args "$@"
confirm_account

cd "$REPO_ROOT"
if [ "$DRY_RUN" -eq 0 ]; then
  for k in 'db_deletion_protection *= *false' 'force_destroy_data *= *true'; do
    grep -Eq "^[[:space:]]*${k}" "$VAR_FILE" || { echo "${VAR_FILE}에 '${k}'가 없다. 지우기 값부터 넣는다." >&2; exit 1; }
  done
fi
require_wipe_values
confirm "환경 ${ENV_NAME}의 자원을 모두 지운다. 되돌릴 수 없다."

run terraform init -input=false -reconfigure -backend-config="$BACKEND_FILE"

log "0) Backup 보관소 잠금 확인·풀기"
VAULT="${NAME_PREFIX}-vault"
if [ "$DRY_RUN" -eq 1 ]; then
  run aws backup describe-backup-vault --backup-vault-name "$VAULT" --query '[Locked, LockDate]' --output text
  run terraform destroy -input=false -auto-approve -var-file="$VAR_FILE" -var install_k8s_addons=true -target='aws_backup_vault_lock_configuration.this[0]'
else
  lock=$(aws backup describe-backup-vault --backup-vault-name "$VAULT" --query '[Locked, LockDate]' --output text 2>/dev/null || true)
  locked=$(cut -f1 <<< "$lock")
  lock_date=$(cut -f2 <<< "$lock")
  if [ -z "$lock" ]; then
    log "보관소 ${VAULT}가 없다. 건너뛴다"
  elif [ "$locked" != "True" ]; then
    log "보관소 ${VAULT}에 잠금이 없다"
  else
    if [ -n "$lock_date" ] && [ "$lock_date" != "None" ] && "$PY" - "$lock_date" <<'PYEOF'
import datetime, sys
v = sys.argv[1]
try:
    t = datetime.datetime.fromtimestamp(float(v), datetime.timezone.utc)
except ValueError:
    t = datetime.datetime.fromisoformat(v.replace("Z", "+00:00"))
sys.exit(0 if t <= datetime.datetime.now(datetime.timezone.utc) else 1)
PYEOF
    then
      echo "보관소 ${VAULT}의 잠금은 ${lock_date}부터 바꿀 수 없다(compliance). 누구도 풀 수 없고, 복구 지점이 남아 있는 동안 보관소를 지울 수 없다." >&2
      echo "README \"지우기\"를 본다. 사람이 판단한다(복구 지점 보관 기간이 끝날 때까지 기다리기 등)." >&2
      exit 1
    fi
    log "보관소 ${VAULT}에 잠금이 있다(잠금 날짜 ${lock_date:-없음}, governance). 잠금 설정만 먼저 지운다"
    confirm "Backup 보관소 잠금을 푼다. 이후 복구 지점을 지울 수 있게 된다."
    terraform destroy -input=false -auto-approve -var-file="$VAR_FILE" -var install_k8s_addons=true -target='aws_backup_vault_lock_configuration.this[0]'
    after=$(aws backup describe-backup-vault --backup-vault-name "$VAULT" --query Locked --output text 2>/dev/null)
    [ "$after" != "True" ] || { echo "잠금이 아직 있다. 권한(backup:DeleteBackupVaultLockConfiguration)을 확인한다." >&2; exit 1; }
    log "잠금을 풀었다"
  fi
fi

CLUSTER=$(tf_out cluster_name)
run aws eks update-kubeconfig --name "$CLUSTER" --region "$AWS_REGION"

log "1) Argo CD 앱과 시험 매니페스트 지우기(내부 ALB 포함)"
run kubectl -n argocd delete application --all --wait=true --timeout=300s
run kubectl delete ingress --all-namespaces --all --wait=true --timeout=300s
run kubectl delete service --all-namespaces --field-selector spec.type=LoadBalancer --wait=true --timeout=300s
run kubectl -n observability delete elasticsearch,kibana --all --ignore-not-found --wait=true --timeout=300s
run kubectl delete namespace precheck-app precheck-netpol venfit-app venfit-agent venfit-erp observability --ignore-not-found --wait=true --timeout=300s
run kubectl -n cicd delete pod precheck-ecr-push precheck-build --ignore-not-found

log "2) 볼륨(PVC) 지우기: Jenkins 등"
# 파드가 볼륨을 쓰고 있으면 PVC가 Terminating에 머문다(12/19 사전 점검). Jenkins를 먼저 0대로 줄인다
run kubectl -n cicd scale statefulset --all --replicas=0
run kubectl -n cicd wait --for=delete pod --all --timeout=300s
run kubectl delete pvc --all-namespaces --all --wait=true --timeout=300s

log "3) ALB 컨트롤러가 만든 로드 밸런서가 사라질 때까지 기다리기"
if [ "$DRY_RUN" -eq 0 ]; then
  for _ in $(seq 1 30); do
    n=$(aws resourcegroupstaggingapi get-resources --resource-type-filters elasticloadbalancing:loadbalancer \
          --tag-filters "Key=elbv2.k8s.aws/cluster,Values=${CLUSTER}" --query 'length(ResourceTagMappingList)' --output text)
    [ "$n" = "0" ] && break
    log "로드 밸런서 ${n}개 남음, 기다린다"; sleep 20
  done
  [ "$n" = "0" ] || { echo "로드 밸런서가 남았다. EC2 콘솔에서 확인한 뒤 다시 돌린다." >&2; exit 1; }
else
  echo "[dry-run] aws resourcegroupstaggingapi get-resources (elbv2.k8s.aws/cluster=${CLUSTER}) 0개가 될 때까지"
fi

log "4) terraform destroy"
# 모든 destroy는 위 confirm에서 이미 물었다. -auto-approve가 없으면 -input=false 때문에 "error asking for approval: EOF"로 멈춘다(12/19)
t0=$(date +%s)
run terraform destroy -input=false -auto-approve -var-file="$VAR_FILE" -var install_k8s_addons=true
log "destroy 걸린 시간: $(( $(date +%s) - t0 ))초"
if [ "$DRY_RUN" -eq 0 ]; then echo "| destroy 끝 | $(date '+%Y-%m-%d %H:%M:%S') | $(( $(date +%s) - t0 )) |" >> "${RESULTS_DIR}/apply-times.md"; fi
log "5) 삭제 대기 비밀 값 바로 지우기(사전 점검만)"
purge_planned_secrets
log "다음: scripts/precheck/99_leftovers.sh --env ${ENV_NAME}"

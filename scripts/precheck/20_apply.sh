#!/usr/bin/env bash
# 20. 본체 apply: init → plan → 사람 확인 → apply, 두 번(클러스터 → 애드온), 마지막에 다시 plan(변경 0이어야 통과)
# 시작·끝 시각과 걸린 시간을 precheck-results/<환경>/apply-times.md 에 남긴다.
#
# 준비: envs/<환경>.tfvars (envs/<환경>.tfvars.example을 복사해 TODO 칸을 채운다), backend.<환경>.hcl (10_bootstrap.sh)
# 사용: AWS_PROFILE=<프로필> scripts/precheck/20_apply.sh [--env precheck|edu] [--dry-run] [--yes]
# shellcheck source=scripts/precheck/lib.sh
source "$(dirname "$0")/lib.sh"
parse_args "$@"
confirm_account

cd "$REPO_ROOT"
if [ "$DRY_RUN" -eq 0 ]; then
  [ -f "$VAR_FILE" ] || { echo "${VAR_FILE}이 없다. ${VAR_FILE}.example을 복사해 TODO 칸을 채운다." >&2; exit 1; }
  [ -f "$BACKEND_FILE" ] || { echo "${BACKEND_FILE}이 없다. 10_bootstrap.sh를 먼저 돌린다." >&2; exit 1; }
  todo=$(grep -n 'TODO(사람)' "$VAR_FILE" | grep -v '^[0-9]*:#' || true)
  if [ -n "$todo" ]; then
    echo "${VAR_FILE}에 아직 채우지 않은 TODO 칸이 있다:" >&2
    grep -n 'TODO(사람)' "$VAR_FILE" >&2
    exit 1
  fi
fi
require_wipe_values

TIMES="${RESULTS_DIR}/apply-times.md"
stamp() { if [ "$DRY_RUN" -eq 0 ]; then echo "| $1 | $(date '+%Y-%m-%d %H:%M:%S') | $2 |" >> "$TIMES"; fi; }
if [ "$DRY_RUN" -eq 0 ] && [ ! -f "$TIMES" ]; then
  printf '| 단계 | 시각 | 걸린 시간(초) |\n|---|---|---|\n' > "$TIMES"
fi

run terraform init -input=false -reconfigure -backend-config="$BACKEND_FILE"

# plan을 JSON으로 남긴다: InfraFit(비용 미리 보기) 입력과 실제 비용 비교용.
# precheck-results/는 커밋하지 않는다. JSON에는 계정 ID와 민감 값이 평문으로 들어갈 수 있어 레포·공유 문서에 올리지 않는다.
save_plan_json() { # $1 plan 파일, $2 저장 이름
  local out="${RESULTS_DIR}/plan-$2.json"
  if [ "$DRY_RUN" -eq 1 ]; then echo "[dry-run] terraform show -json $1 > ${out}"; return; fi
  if terraform show -json "$1" > "$out"; then log "plan JSON: ${out}"; else log "plan JSON 저장 실패(apply는 계속): $1"; fi
}

phase() { # $1 단계 이름, 나머지: 추가 -var
  local name="$1"; shift
  local t0
  t0=$(date +%s)
  stamp "${name} 시작" "-"
  run terraform plan -input=false -var-file="$VAR_FILE" "$@" -out="${name}.tfplan"
  save_plan_json "${name}.tfplan" "${name}"
  confirm "위 plan을 apply 한다(${name})."
  run terraform apply -input=false "${name}.tfplan"
  run rm -f "${name}.tfplan"
  stamp "${name} 끝" "$(( $(date +%s) - t0 ))"
  log "${name} 걸린 시간: $(( $(date +%s) - t0 ))초"
}

# 1차: 네트워크, VPN, 시연 온프레미스, 클러스터, Aurora (애드온 없이)
# 애드온이 이미 state에 있으면(2차가 실패해 다시 돌릴 때) 1차를 건너뛴다.
# install_k8s_addons=false로 plan하면 설치된 애드온을 모두 지웠다가 2차에서 다시 깔기 때문이다(12/19 사전 점검).
if [ "$DRY_RUN" -eq 0 ] && grep -q '^helm_release\.alb_controller' <<< "$(terraform state list 2>/dev/null)"; then
  log "애드온이 이미 있다. 1-cluster를 건너뛰고 2-addons만 한다(2-addons plan에 클러스터 변경도 들어 있다)"
  stamp "1-cluster 건너뜀(애드온 있음)" "-"
else
  phase "1-cluster" -var install_k8s_addons=false
fi
# 2차: ALB 컨트롤러, External Secrets, EBS CSI, Argo CD, Jenkins, PriorityClass
phase "2-addons" -var install_k8s_addons=true

# kubectl 연결
run aws eks update-kubeconfig --name "$(tf_out cluster_name)" --region "$AWS_REGION"

# 다시 plan: 변경 0이어야 한다(종료 코드 0 = 변경 없음, 2 = 변경 있음)
log "두 번째 plan (변경 0이어야 통과)"
if [ "$DRY_RUN" -eq 1 ]; then
  run terraform plan -input=false -var-file="$VAR_FILE" -var install_k8s_addons=true -detailed-exitcode
  exit 0
fi
set +e
terraform plan -input=false -var-file="$VAR_FILE" -var install_k8s_addons=true -detailed-exitcode -no-color > "${RESULTS_DIR}/second-plan.txt"
rc=$?
set -e
case "$rc" in
  0) result "두 번째 plan" PASS "변경 0" ;;
  2) result "두 번째 plan" FAIL "변경이 남았다: ${RESULTS_DIR}/second-plan.txt" ;;
  *) result "두 번째 plan" FAIL "plan 오류(${rc}): ${RESULTS_DIR}/second-plan.txt" ;;
esac
write_results "apply.md"
log "다음: scripts/precheck/30_verify.sh --env ${ENV_NAME}"

#!/usr/bin/env bash
# 계정 사전 확인 (12/20까지). 조회 명령만 쓴다: get, list, describe, simulate.
# AWS 자원을 만들거나 바꾸지 않는다.
#
# 사용: AWS_PROFILE=bootcamp scripts/preflight.sh
# 결과: 통과 / 실패 / 직접 확인. 실패가 하나라도 있으면 종료 코드 1.
set -uo pipefail

export AWS_PROFILE="${AWS_PROFILE:-bootcamp}"
export AWS_REGION="${AWS_REGION:-ap-northeast-2}"
export AWS_PAGER=""
AZS="${AZS:-a b c}"
NODE_TYPES="${NODE_TYPES:-t3.large t3a.large}"
NEED_ONDEMAND_VCPU=16   # 1/16~1/22: 노드 6대 x 2 + 시연 EC2 2 = 14, 여유 포함 16
NEED_SPOT_VCPU=12       # 1/12~1/15: Spot t3.large 6대 x 2
NEED_EIP=4              # NAT 3개 + 시연 EC2 1개
NEED_VPC=2              # 벤핏 VPC + 시연용 VPC

fails=0
ok()    { printf '[통과] %s\n' "$*"; }
bad()   { printf '[실패] %s\n' "$*"; fails=$((fails + 1)); }
check() { printf '[직접 확인] %s\n' "$*"; }

# 이름에 글자가 들어간 한도 값을 찾는다. 적용 값이 없으면 기본값을 본다.
quota() { # $1 service-code, $2 JMESPath 조건
  local v
  v=$(aws service-quotas list-service-quotas --service-code "$1" \
        --query "Quotas[?$2].Value | [0]" --output text 2>/dev/null)
  if [ -z "$v" ] || [ "$v" = "None" ]; then
    v=$(aws service-quotas list-aws-default-service-quotas --service-code "$1" \
          --query "Quotas[?$2].Value | [0]" --output text 2>/dev/null)
  fi
  [ "$v" = "None" ] && v=""
  printf '%s' "${v%%.*}"
}

echo "== 프로필 ${AWS_PROFILE}, 리전 ${AWS_REGION}"

# 1. 자격 증명
arn=$(aws sts get-caller-identity --query Arn --output text 2>/dev/null)
if [ -z "$arn" ]; then
  bad "자격 증명을 읽지 못했다. 'aws configure --profile ${AWS_PROFILE}'부터 한다."
  exit 1
fi
account=$(printf '%s' "$arn" | cut -d: -f5)
case "$arn" in
  *:root) bad "루트 계정 자격 증명이다. IAM 사용자로 바꾼다." ;;
  *) ok "자격 증명: ${arn%%/*}/... (계정 ${account})" ;;
esac

# 2. 가용 영역
for z in $AZS; do
  st=$(aws ec2 describe-availability-zones --zone-names "${AWS_REGION}${z}" \
        --query 'AvailabilityZones[0].State' --output text 2>/dev/null)
  if [ "$st" = "available" ]; then ok "영역 ${AWS_REGION}${z} 사용 가능"
  else bad "영역 ${AWS_REGION}${z} 상태: ${st:-조회 실패}"; fi
done

# 3. 영역마다 노드 인스턴스 유형
for t in $NODE_TYPES; do
  have=$(aws ec2 describe-instance-type-offerings --location-type availability-zone \
          --filters "Name=instance-type,Values=${t}" \
          --query 'InstanceTypeOfferings[].Location' --output text 2>/dev/null)
  for z in $AZS; do
    case " $have " in
      *"${AWS_REGION}${z}"*) ok "${t}: ${AWS_REGION}${z}에서 제공" ;;
      *) if [ "$t" = "t3.large" ]; then
           bad "${t}: ${AWS_REGION}${z}에서 제공하지 않음. variables.tf의 azs에서 이 영역을 d로 바꾼다."
         else
           check "${t}: ${AWS_REGION}${z}에서 제공하지 않음(Spot 후보 하나가 빠질 뿐)"
         fi ;;
    esac
  done
done

# 4. 한도
od=$(quota ec2 "contains(QuotaName, 'Running On-Demand Standard')")
if [ -z "$od" ]; then check "온디맨드 vCPU 한도를 읽지 못했다. Service Quotas 콘솔에서 'Running On-Demand Standard instances'를 본다."
elif [ "$od" -ge "$NEED_ONDEMAND_VCPU" ]; then ok "온디맨드 Standard vCPU 한도 ${od} (필요 ${NEED_ONDEMAND_VCPU})"
else bad "온디맨드 Standard vCPU 한도 ${od} < ${NEED_ONDEMAND_VCPU}. 시연 주간 전에 한도 증가를 신청한다."; fi

sp=$(quota ec2 "contains(QuotaName, 'Standard') && contains(QuotaName, 'Spot')")
if [ -z "$sp" ]; then check "Spot vCPU 한도를 읽지 못했다. Service Quotas 콘솔에서 'All Standard Spot Instance Requests'를 본다."
elif [ "$sp" -ge "$NEED_SPOT_VCPU" ]; then ok "Spot Standard vCPU 한도 ${sp} (필요 ${NEED_SPOT_VCPU})"
else bad "Spot Standard vCPU 한도 ${sp} < ${NEED_SPOT_VCPU}"; fi

eip=$(quota ec2 "contains(QuotaName, 'Elastic IP')")
used_eip=$(aws ec2 describe-addresses --query 'length(Addresses)' --output text 2>/dev/null || echo "")
if [ -z "$eip" ] || [ -z "$used_eip" ]; then check "EIP 한도·사용량을 읽지 못했다(한도 ${eip:-?}, 사용 ${used_eip:-?})."
elif [ $((eip - used_eip)) -ge "$NEED_EIP" ]; then ok "EIP 한도 ${eip}, 사용 중 ${used_eip}, 남은 $((eip - used_eip)) (필요 ${NEED_EIP})"
else bad "EIP 남은 수 $((eip - used_eip)) < ${NEED_EIP} (한도 ${eip}, 사용 중 ${used_eip})"; fi

vq=$(quota vpc "QuotaName=='VPCs per Region'")
used_vpc=$(aws ec2 describe-vpcs --query 'length(Vpcs)' --output text 2>/dev/null || echo "")
if [ -z "$vq" ] || [ -z "$used_vpc" ]; then check "VPC 한도·사용량을 읽지 못했다(한도 ${vq:-?}, 사용 ${used_vpc:-?})."
elif [ $((vq - used_vpc)) -ge "$NEED_VPC" ]; then ok "VPC 한도 ${vq}, 사용 중 ${used_vpc} (필요 ${NEED_VPC})"
else bad "VPC 남은 수 $((vq - used_vpc)) < ${NEED_VPC}"; fi

# 5. 권한 (IAM 정책 시뮬레이터, 실제로 실행하지 않는다)
case "$arn" in
  *:assumed-role/*) src="arn:aws:iam::${account}:role/$(printf '%s' "$arn" | cut -d/ -f2)" ;;
  *) src="$arn" ;;
esac
actions="iam:CreateRole iam:PassRole iam:CreateOpenIDConnectProvider scheduler:CreateSchedule \
eks:CreateCluster ec2:CreateVpc ec2:CreateVpnConnection rds:CreateDBInstance \
cloudtrail:CreateTrail guardduty:CreateDetector backup:CreateBackupVault \
bedrock:CreateInferenceProfile ecr:CreateRepository secretsmanager:CreateSecret s3:CreateBucket"
# shellcheck disable=SC2086
sim=$(aws iam simulate-principal-policy --policy-source-arn "$src" --action-names $actions \
       --query 'EvaluationResults[].[EvalActionName,EvalDecision]' --output text 2>/dev/null)
if [ -z "$sim" ]; then
  check "권한 시뮬레이터를 쓸 수 없다(iam:SimulatePrincipalPolicy 없음). 특히 iam:CreateRole 가능 여부를 강사에게 확인한다."
else
  while read -r act dec; do
    [ -z "$act" ] && continue
    if [ "$dec" = "allowed" ]; then ok "권한 ${act}"
    else
      case "$act" in
        iam:CreateRole|iam:PassRole|iam:CreateOpenIDConnectProvider|scheduler:CreateSchedule)
          check "권한 ${act}: ${dec}. bootstrap은 create_github_roles=false, 본체는 enable_work_hours_schedule=false로 둔다(README)." ;;
        *) bad "권한 ${act}: ${dec}" ;;
      esac
    fi
  done <<< "$sim"
  check "시뮬레이터는 조직 SCP를 모두 반영하지 못할 수 있다. '거부'가 없어도 bootstrap 적용 때 다시 본다."
fi

# 6. Bedrock 기본 모델 프로필 (README: Haiku 5.5, 서울은 global 프로필)
prof=$(aws bedrock list-inference-profiles --type-equals SYSTEM_DEFINED \
        --query "inferenceProfileSummaries[?inferenceProfileId=='global.anthropic.claude-haiku-5-5'].inferenceProfileId | [0]" \
        --output text 2>/dev/null)
if [ "$prof" = "global.anthropic.claude-haiku-5-5" ]; then ok "Bedrock 프로필 global.anthropic.claude-haiku-5-5 있음"
else check "Bedrock 프로필 global.anthropic.claude-haiku-5-5를 찾지 못했다(${prof:-조회 실패}). 콘솔에서 모델 사용 신청을 확인한다."; fi
check "Bedrock 모델 사용 승인(Model access)은 조회로 알 수 없다. 콘솔에서 본다."

echo
if [ "$fails" -eq 0 ]; then echo "== 실패 없음. '직접 확인' 항목만 사람이 본다."
else echo "== 실패 ${fails}개"; exit 1; fi

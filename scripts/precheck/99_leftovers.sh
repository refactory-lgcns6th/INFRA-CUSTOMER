#!/usr/bin/env bash
# 99. 남은 유료 자원 찾기(조회만). 남은 게 있으면 목록과 지우는 명령을 출력한다. 지우는 것은 사람이 한다.
# 대상: NAT, EIP, EBS 볼륨, 로드 밸런서, VPN 연결, RDS 인스턴스·스냅샷, 로그 그룹, ECR 저장소, S3 버킷(state 버킷 포함), 비밀 값
#
# 사용: AWS_PROFILE=<프로필> scripts/precheck/99_leftovers.sh [--env precheck|edu] [--dry-run] [--yes]
# shellcheck source=scripts/precheck/lib.sh
source "$(dirname "$0")/lib.sh"
parse_args "$@"
confirm_account
set +e

P="$NAME_PREFIX"
found=0
show() { # $1 종류, $2 목록(줄마다 하나), $3 지우는 명령 틀(%s 자리에 ID)
  local kind="$1" list="$2" cmd="$3" id
  if [ "$DRY_RUN" -eq 1 ]; then return; fi
  if [ -z "$list" ] || [ "$list" = "None" ]; then result "$kind" PASS "남은 것 없음"; return; fi
  result "$kind" FAIL "$(tr '\n\t' '  ' <<< "$list")"
  found=1
  for id in $list; do printf '  지우기: %s\n' "${cmd//%s/$id}"; done
}

show "NAT 게이트웨이" "$(query aws ec2 describe-nat-gateways --filter "Name=tag:Project,Values=venfit" "Name=state,Values=pending,available,deleting" --query 'NatGateways[].NatGatewayId' --output text)" \
  "aws ec2 delete-nat-gateway --nat-gateway-id %s"
show "EIP" "$(query aws ec2 describe-addresses --filters "Name=tag:Project,Values=venfit" --query 'Addresses[].AllocationId' --output text)" \
  "aws ec2 release-address --allocation-id %s"
show "EBS 볼륨(연결 안 됨)" "$(query aws ec2 describe-volumes --filters "Name=status,Values=available" --query 'Volumes[].VolumeId' --output text)" \
  "aws ec2 delete-volume --volume-id %s"
show "로드 밸런서" "$(query aws elbv2 describe-load-balancers --query 'LoadBalancers[].LoadBalancerArn' --output text)" \
  "aws elbv2 delete-load-balancer --load-balancer-arn %s"
show "VPN 연결" "$(query aws ec2 describe-vpn-connections --filters "Name=state,Values=pending,available" --query 'VpnConnections[].VpnConnectionId' --output text)" \
  "aws ec2 delete-vpn-connection --vpn-connection-id %s"
show "RDS 인스턴스" "$(query aws rds describe-db-instances --query "DBInstances[?starts_with(DBInstanceIdentifier, '${P}')].DBInstanceIdentifier" --output text)" \
  "aws rds delete-db-instance --db-instance-identifier %s --skip-final-snapshot"
show "RDS 스냅샷(수동)" "$(query aws rds describe-db-snapshots --snapshot-type manual --query "DBSnapshots[?starts_with(DBSnapshotIdentifier, '${P}')].DBSnapshotIdentifier" --output text)" \
  "aws rds delete-db-snapshot --db-snapshot-identifier %s"
show "로그 그룹" "$(query aws logs describe-log-groups --query "logGroups[?contains(logGroupName, '${P}')].logGroupName" --output text)" \
  "aws logs delete-log-group --log-group-name %s"
show "ECR 저장소" "$(query aws ecr describe-repositories --query "repositories[?starts_with(repositoryName, '${P}/')].repositoryName" --output text)" \
  "aws ecr delete-repository --force --repository-name %s"
show "S3 버킷" "$(query aws s3api list-buckets --query "Buckets[?starts_with(Name, '${P}-')].Name" --output text)" \
  "aws s3 rb s3://%s --force   # state 버킷(${P}-tfstate-*)은 모든 환경을 다 쓴 뒤 마지막에. 버전 보관 버킷은 콘솔 '비우기'가 확실하다"
show "비밀 값" "$(query aws secretsmanager list-secrets --include-planned-deletion --query "SecretList[?starts_with(Name, '${P}/')].Name" --output text)" \
  "aws secretsmanager delete-secret --force-delete-without-recovery --secret-id %s"
show "Backup 보관소" "$(query aws backup list-backup-vaults --query "BackupVaultList[?starts_with(BackupVaultName, '${P}')].BackupVaultName" --output text)" \
  "aws backup delete-backup-vault --backup-vault-name %s   # 복구 지점을 먼저 지운다"

if [ "$DRY_RUN" -eq 1 ]; then
  result "남은 자원" SKIP "dry-run"
fi
write_results "leftovers.md"
[ "$DRY_RUN" -eq 1 ] && exit 0
if [ "$found" -eq 1 ]; then
  log "남은 자원이 있다. 위 명령은 사람이 확인하고 실행한다(EBS·로드 밸런서는 다른 프로젝트 것일 수 있으니 이름·태그를 본다)."
  exit 1
fi
log "남은 유료 자원 없음. Cost Explorer에서 다음 날 비용이 0에 가까운지 본다."

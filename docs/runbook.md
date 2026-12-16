# 적용 순서 점검표 (12/17 ~ 1/23)

README "처음 시작하는 순서"를 날짜와 확인 항목으로 다시 묶은 표다. 명령과 설정의 자세한 설명은 README가 기준이다.
**apply·destroy·kubectl apply는 모두 사람이 한다.** Claude는 plan까지만 한다.

표시: ☐ 할 일, (사람) 콘솔·적용처럼 사람이 해야 하는 일

## 0. 계정 받기 전 (지금)

- ☐ 이 레포, INFRA-CENTRAL, venfit-deploy의 main 자동 검사가 통과 상태인지 본다.
- ☐ 노트북에 AWS CLI, Session Manager 플러그인, terraform(1.10 이상), kubectl을 설치한다.

## 1. 계정을 받은 날 ~ 12/20: 사전 확인

- ☐ (사람) IAM 사용자 액세스 키를 프로필 `bootcamp`로 등록한다. 루트 계정 키는 쓰지 않는다.
- ☐ `AWS_PROFILE=bootcamp scripts/preflight.sh` 를 돌린다. 조회만 한다.
  - [실패]가 있으면 적용하지 않는다. 한도 부족은 Service Quotas에서 증가 신청(사람), 영역 문제는 `azs` 변경 PR.
  - [직접 확인]의 `iam:CreateRole`이 거부면 bootstrap은 `create_github_roles=false`, 본체는 `enable_work_hours_schedule=false`(README "스케줄러 IAM 역할을 만들 수 없을 때").
- ☐ (사람) Bedrock 콘솔 → Model access에서 Claude Haiku 5.5 사용 신청.

## 2. bootstrap (계정당 한 번, 로컬 state)

- ☐ (사람) `cd bootstrap && terraform init && terraform apply -var aws_profile=bootcamp`
- ☐ 출력의 state 버킷 이름, plan·apply 역할 ARN을 적어 둔다(비밀 값 아님).
- ☐ (사람) GitHub 레포 설정 → Variables
  - 레포 변수: `AWS_REGION`, `TF_STATE_BUCKET`, `AWS_PLAN_ROLE_ARN`, `BUDGET_EMAILS`
  - Environment `customer` 변수: `AWS_APPLY_ROLE_ARN`
- ☐ 빈 PR(예: 문서 한 줄)을 올려 `plan` 작업이 돌고 성공하는지 본다.

## 3. 본체 1차 (12/21 이전)

- ☐ `terraform.tfvars`(커밋 안 함)를 `terraform.tfvars.example`에서 만든다. `install_k8s_addons = false`, `demo_ha = false`.
- ☐ PR의 plan에서 만들어지는 수를 본다. 지워지는 자원이 없어야 한다.
- ☐ (사람) main 병합 → Actions → terraform → **Run workflow**(apply).
- ☐ `terraform output ha_status`: NAT 1개, RDS multi_az false, 노드 SPOT.
- ☐ (사람) Billing 콘솔 → 비용 할당 태그에서 `Component` 활성화(첫 apply 직후).

## 4. 본체 2차 (클러스터 도구)

- ☐ `install_k8s_addons = true` → plan 확인 → (사람) apply.
- ☐ `terraform output kubeconfig_command`로 kubectl 연결. `kubectl get nodes`(근무시간에만 노드가 있다).
- ☐ `kubectl get priorityclass venfit-business venfit-platform`, `kubectl get storageclass gp3`.

## 5. 비밀 값과 연결

- ☐ (사람) Secrets Manager에 값 넣기: `venfit-customer-a/erp`(시연이면 README "벤핏(BE) 연결 값"), `central`, `web-search`, `slack`.
- ☐ 근무시간에 VPN 터널 1이 UP인지 본다(VPC 콘솔 → Site-to-Site VPN).
- ☐ 시연 EC2 설치 로그 `/var/log/venfit-demo-onprem.log`(SSM 셸)에서 ERP 2종·Keycloak·메일 서버가 떴는지 본다.

## 6. 배포 레포 연결 (venfit-deploy)

- ☐ venfit-deploy `platform/overlays/customer-a/service-accounts.yaml`의 `ACCOUNT_ID`를 실제 계정 번호로 바꾸는 PR.
- ☐ (사람) `kubectl apply -n argocd -f argocd/root.yaml` (처음 한 번만).
- ☐ Argo CD 화면(`kubectl -n argocd port-forward ...`)에서 `platform` 앱이 Synced·Healthy인지 본다.
- ☐ `kubectl get secretstore -A`가 모두 Ready인지 본다.

## 7. 운영 기간 (12/21 ~ 1/22)

- ☐ 매일 아침: 노드·RDS·시연 EC2가 켜졌는지. 저녁: 꺼졌는지(스케줄).
- ☐ (사람) 12/25, 1/1 아침: 노드 0대, RDS 중지(README "운영 시간").
- ☐ 주 1회: Cost Explorer에서 `Component`별 비용, 예산 경보 메일 확인.

## 8. 시연 주간 (1/19 ~ 1/22)

켜는 날짜와 시각은 **미정**이다. 아래는 README에 적어 둔 1/19(월) 아침 기준.

- ☐ RDS 상태가 "사용 가능"인지 본다(08:40 시작 뒤).
- ☐ `demo_ha = true` PR → plan 확인(노드 그룹 교체, NAT 2개 추가, RDS multi_az) → (사람) apply. 30분 안팎.
- ☐ `terraform output ha_status`: NAT 3개, RDS multi_az true, 노드 ON_DEMAND 6대.
- ☐ (사람) 장애 시험: a 영역 노드 drain, RDS 강제 장애 조치, 남은 두 영역에서 화면·에이전트 확인 → uncordon.

## 9. 정리 (1/23)

- ☐ `db_deletion_protection = false` PR → (사람) apply.
- ☐ (사람) 감사·CloudTrail 버킷 비우기(관리자 권한), Backup 복구 지점 처리(README "비용").
- ☐ (사람) `terraform destroy`. 마지막에 bootstrap도 destroy(state 버킷은 비운 뒤).
- ☐ Cost Explorer에서 다음 날 비용이 0에 가까운지 본다.

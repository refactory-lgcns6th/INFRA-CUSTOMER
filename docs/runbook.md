# 적용 순서 점검표 (12/17 ~ 1/23)

README "처음 시작하는 순서"를 날짜와 확인 항목으로 다시 묶은 표다. 명령과 설정의 자세한 설명은 README가 기준이다.
**apply·destroy·kubectl apply는 모두 사람이 한다.** Claude는 plan까지만 한다.

표시: ☐ 할 일, (사람) 콘솔·적용처럼 사람이 해야 하는 일

일정 (작업 지시 v6)
- 12/22(화): 팀원 개인 계정에서 사전 점검 하루. 오전 고객사 만들고 지우기, 오후 중앙 만들고 지우기(동시에 띄우지 않음). [precheck.md](precheck.md)
- 1/12(화): 교육용 계정에 본 배포. AWS 사용 기간 1/12~1/22
- 1/15(금) 18:00 뒤: 노드 Spot → 온디맨드
- 매주 월요일 아침: 새 노드 AMI가 나왔는지 확인, 긴급 보안 수정이 있을 때만 교체([node-patching.md](node-patching.md))
- 1/23(토): 전부 삭제

그 전 개발과 E2E는 각자 노트북에서 docker compose로 한다(LLM은 팀 Claude API 키, 가상 고객사 데이터만).

## 0. 지금 ~ 12/21: 준비

- ☐ 이 레포, venfit-infra-central, venfit-deploy의 main 자동 검사가 통과 상태인지 본다.
- ☐ 노트북에 terraform(1.10 이상), kubectl, helm, AWS CLI v2, Session Manager 플러그인, python3, make를 설치한다.
- ☐ (사람) [precheck.md](precheck.md) "미리 할 일": 개인 계정 IAM 사용자·프로필, 한도 확인·증가 신청, Bedrock Haiku 5.5 사용 신청.
- ☐ `make precheck-dry-run`으로 명령 순서를 한 번 읽어 본다(AWS 접속 없음).

## 1. 12/22(화): 사전 점검 (개인 계정)

[precheck.md](precheck.md) "당일 순서"를 그대로 따른다. 09:00 고객사(preflight → bootstrap → apply → verify) → 12:00 고객사 권한 목록 → 12:15 고객사 destroy·leftovers → 13:30 중앙(venfit-infra-central, 같은 계정, 고객사를 다 지운 뒤) 만들기·확인·권한 목록·지우기 → 15:30 state 버킷 정리. 연결 시험과 장애 전환은 이날 하지 않는다(1/12 주 교육용 계정).

- ☐ 끝나면 `precheck-results/precheck/*.md`의 결과와 걸린 시간을 팀에 공유한다(계정 ID는 지우고).
- ☐ 권한 목록 초안을 `docs/required-permissions.md`에 옮기는 PR.
- ☐ FAIL로 드러난 코드 문제는 1/12 전에 PR로 고친다.
- ☐ `99_leftovers.sh`가 "남은 유료 자원 없음"을 낼 때까지 정리한다. 다음 날 Cost Explorer를 본다.

## 2. 교육용 계정을 받으면 ~ 1/11

- ☐ (사람) 교육용 계정 IAM 사용자 액세스 키를 프로필(예: `bootcamp`)로 등록한다.
- ☐ `AWS_PROFILE=bootcamp make precheck-preflight ENV=edu`. [실패]가 있으면 적용하지 않는다.
  - `iam:CreateRole`이 거부면 `envs/edu.tfvars`에 `enable_work_hours_schedule = false` 등(README "스케줄러 IAM 역할을 만들 수 없을 때"), `docs/required-permissions.md`로 권한을 요청한다.
- ☐ (사람) Bedrock Haiku 5.5 사용 신청, 한도 증가 신청(온디맨드 16, Spot 12).
- ☐ (사람) 교육용 계정에서 Site-to-Site VPN을 만들 수 있는지 확인한다(VPC 콘솔 → Site-to-Site VPN 연결 화면이 열리는지, 계정 설정·SCP로 막혀 있지 않은지). 교육용 계정이 막혀 있으면 시연 구조를 다시 정해야 하므로 일찍 확인한다.

## 3. 1/12(화): 본 배포

- ☐ `cp envs/edu.tfvars.example envs/edu.tfvars`, TODO 칸 채우기.
- ☐ `AWS_PROFILE=bootcamp make precheck-bootstrap ENV=edu` (GitHub 역할도 만든다. 권한이 없으면 README 2번의 `create_github_roles=false`).
- ☐ (사람) GitHub 레포 변수: `AWS_REGION`, `TF_STATE_BUCKET`, `AWS_PLAN_ROLE_ARN`, `BUDGET_EMAILS`, Environment `customer`의 `AWS_APPLY_ROLE_ARN`.
- ☐ `AWS_PROFILE=bootcamp make precheck-apply ENV=edu` (또는 main에서 Actions → terraform → Run workflow).
- ☐ `terraform output ha_status`: NAT 3개, Aurora 인스턴스 영역 a·b·c, 노드 SPOT 6대, 노드 서브넷 3개.
- ☐ (사람) Billing 콘솔 → 비용 할당 태그에서 `Component` 활성화(첫 apply 직후).
- ☐ `AWS_PROFILE=bootcamp SKIP_SCHEDULE=1 make precheck-verify ENV=edu` (스케줄은 저녁에 실제로 돈다). VPN 터널, ERP 어댑터 → 시연 ERP, 시연 EC2 → 내부 ALB도 본다(12/22에 VPN을 못 켰다면 여기서 처음 확인한다). FAIL이면 [precheck.md](precheck.md) "FAIL이 나면"의 VPN 줄.
- ☐ 중앙 연결 시험(12/22에서 옮김, 아래 4의 `root.yaml` 적용 **전**): 중앙 운영 계정이 떠 있고 중앙 `make precheck-verify ENV=prod`가 `link.env`를 만든 뒤, `AWS_PROFILE=bootcamp LINK_ENV=<중앙 레포>/precheck-results/prod/link.env make precheck-link ENV=edu`. 계약(manifest 형식, 인증 헤더, 서명)에 문제가 있으면 1/22 전에 고칠 수 있게 첫날 한다.

## 4. 1/12: 비밀 값과 배포 레포 연결

- ☐ (사람) Secrets Manager에 값 넣기: `venfit-customer-a/erp`(README "벤핏(BE) 연결 값"), `central`, `web-search`, `slack`, `slack-deploy`(`{"slack-token": "xoxb-..."}`, Slack 앱 봇 토큰, 권한 `chat:write`, 알림 채널에 앱 초대).
- ☐ (사람) 알림 채널이 정해지면 `envs/edu.tfvars`에 `argocd_slack_channel`과 `aws_alert_slack_webhook_url`(Slack 수신 웹훅)을 넣고 plan → apply.
- ☐ venfit-deploy `ACCOUNT_ID` 자리를 실제 계정 번호로 바꾸는 PR.
- ☐ (사람) `kubectl apply -n argocd -f argocd/root.yaml` (venfit-deploy, 처음 한 번만). 사전 점검 시험 앱(`precheck-app`)이 남아 있으면 `kubectl -n argocd delete application precheck-app`.
- ☐ `kubectl get secretstore -A`가 모두 Ready인지 본다.

## 5. 운영 기간 (1/12 ~ 1/22)

- ☐ 매일 아침: 노드 6대·Aurora·시연 EC2가 켜졌는지. 저녁: 꺼졌는지(스케줄).
- ☐ 주 2회: Cost Explorer에서 `Component`별 비용, 예산 경보 메일 확인.
- ☐ (사람) 1/12~1/16 중 장애 전환 시험(README "장애 전환 시험", `make precheck-failover ENV=edu`).

## 6. 1/15(금) 18:00 뒤: Spot → 온디맨드

- ☐ 노드가 0대인지 본다.
- ☐ `envs/edu.tfvars`에 `node_capacity_type = "ON_DEMAND"` → plan(노드 그룹 교체, ASG 스케줄 다시 걸림) → (사람) apply.
- ☐ 1/18(월) 08:50에 온디맨드 6대가 뜨는지 본다.

## 7. 1/23(토): 정리

- ☐ `envs/edu.tfvars`에 `db_deletion_protection = false`, `force_destroy_data = true` → (사람) apply.
- ☐ Backup 보관소 잠금: `90_destroy.sh`가 맨 먼저 잠금을 확인하고, governance면 확인 질문 뒤 잠금 설정만 먼저 지운다(`terraform destroy -target`). compliance로 잠겼으면 멈춘다(README "지우기").
- ☐ (사람) `AWS_PROFILE=bootcamp make precheck-destroy ENV=edu` → `make precheck-leftovers ENV=edu`.
- ☐ (사람) 마지막에 bootstrap state 버킷을 비우고 지운다(`99_leftovers.sh`가 명령을 알려 준다).
- ☐ 다음 날 Cost Explorer에서 비용이 0에 가까운지 본다.

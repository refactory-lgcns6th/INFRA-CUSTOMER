# 교육용 계정에 필요한 권한 (초안)

**12/22 사전 점검 뒤에 채운다.** 개인 계정(관리자 권한)에서 apply·점검하며 실제로 쓴 권한을 IAM Access Analyzer로 뽑아 여기에 정리하고, 교육용 계정 권한 요청의 근거로 쓴다([precheck.md](precheck.md) "권한 목록 뽑기").

- 뽑은 날:
- 분석 기간(시작~끝, KST):
- 주체(apply 한 사람 ARN, 계정 ID는 적지 않는다):
- 원본: `precheck-results/` 의 생성 정책 JSON(커밋하지 않음)

## 서비스별 요약

| 서비스 | 필요한 동작(요약) | 이 레포의 어느 자원 | 교육용 계정에서 막힐 가능성 |
|---|---|---|---|
| IAM | 역할·정책 만들기, `iam:PassRole` | IRSA, 스케줄러, CloudTrail, Backup, 흐름 로그, 노드 역할 | 높음: 막히면 `enable_*` 끄기(README) |
| EC2·VPC | VPC, 서브넷, NAT, EIP, VPN, 보안 그룹, 인스턴스 | `network.tf`, `vpn.tf`, `demo_onprem.tf` | |
| EKS | 클러스터, 노드 그룹, 애드온, 액세스 항목 | `eks.tf`, `eks_addons.tf` | |
| RDS(Aurora) | 클러스터, 인스턴스 3개, 서브넷 그룹, 클러스터 시작·중지(스케줄) | `aurora.tf`, `schedule.tf` | |
| S3·ECR·SQS·Secrets Manager | 버킷·저장소·큐·비밀 값 | `s3.tf`, `platform.tf`, `messaging.tf` | |
| Bedrock | 애플리케이션 추론 프로필 만들기(`bedrock:CreateInferenceProfile`, `bedrock:TagResource`), 모델 사용 신청 | `bedrock.tf` | 확인 필요 |
| EventBridge Scheduler·Auto Scaling | 예약 작업 | `schedule.tf` | |
| EventBridge 규칙·API 대상·연결 | AWS 이벤트 → Slack(`aws_alert_slack_webhook_url`이 있을 때만) | `alerts.tf` | 연결이 Secrets Manager 비밀 값을 자동으로 만든다 |
| CloudTrail·CloudWatch Logs·GuardDuty·Backup·Budgets | | `security.tf`, `platform.tf` | |

## 결과에 나오지 않아 손으로 더하는 권한

- `iam:PassRole`(Access Analyzer 생성 정책에 들어가지 않는다)
- `backup:DeleteBackupVaultLockConfiguration`(1/23 삭제 때 `90_destroy.sh`가 보관소 잠금을 푼다. 사전 점검은 잠금을 꺼서 기록에 나오지 않는다)
- S3 객체 단위 동작(트레일이 관리 이벤트만 기록한다)

## 확인 필요

- 교육용 계정에서 IAM 역할을 만들 수 있는가? 안 되면 스케줄(`enable_work_hours_schedule`), CloudTrail, Backup, 흐름 로그를 끄고 대안을 쓴다(README).

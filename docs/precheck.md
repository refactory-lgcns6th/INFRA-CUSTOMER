# 사전 점검 (12/22, 팀원 개인 계정에서 하루)

1/12 교육용 계정 본 배포 전에, 같은 코드를 **팀원 개인 계정**에서 만들어 확인하고 **같은 날 전부 지운다**.
개인 계정은 관리자 권한이라, 여기서 실제로 쓴 권한을 뽑아 교육용 계정 권한 요청의 근거로 쓴다([required-permissions.md](required-permissions.md)).

- 비용: 하루 약 7~10 USD(신청서 v15와 별도). 예산 경보는 10 USD.
- GuardDuty는 켜지 않는다(`enable_guardduty = false`).
- 3개 영역·노드 6대·RDS Multi-AZ는 본 배포와 같게 둔다.
- 스케줄은 끄고(`enable_work_hours_schedule = false`) 당일 수동으로 시험한다.
- 같은 날 지우고 다시 만들 수 있게 아래 값을 쓴다(`envs/precheck.tfvars.example`).

  | 변수 | 사전 점검 | 본 배포(교육용) | 이유 |
  |---|---|---|---|
  | `secret_recovery_window_days` | 0 | 0 | 지운 비밀 값 이름을 바로 다시 쓴다 |
  | `force_destroy_data` | true | false(1/23 삭제 직전에 true) | S3 객체·ECR 이미지·Backup 복구 지점이 남아도 destroy |
  | `db_deletion_protection` | false | true(1/23 삭제 직전에 false) | RDS를 지울 수 있게 |
  | `db_skip_final_snapshot` | true | false | 마지막 스냅샷이 남으면 요금과 이름 충돌 |
  | `enable_backup_vault_lock` | false | true | 잠금이 있으면 보관 기간(7일) 안에는 복구 지점을 못 지운다 |
  | `enable_guardduty` | false | true(계정 허용 시) | |
  | `budget_limit_usd` | 10 | 240 | |

계정 이식성: 계정 ID·역할 ARN·버킷 이름은 코드에 적지 않는다. 버킷 이름에는 계정 ID를 붙인다(`data.aws_caller_identity`). state 버킷도 계정마다 bootstrap이 만들고, 잠금은 S3 잠금 파일(`use_lockfile`)이라 DynamoDB 잠금 테이블이 없다. 계정마다 `backend.<환경>.hcl`을 따로 둔다(예시만 커밋).

## 점검 표

| 순서 | 확인 내용 | 통과 기준 |
|---|---|---|
| 1 | 빈 계정에서 `plan` → `apply`, 바로 다시 `plan` | 오류 없음, 걸린 시간 기록, 두 번째 plan은 변경 0 |
| 2 | EKS 1.35·AL2023 노드 6대, 애드온 | 영역마다 2대, Spot 확보, 애드온 모두 정상 |
| 3 | IRSA | External Secrets가 비밀 값을 가져오고, 에이전트가 Haiku를 호출하고, 허용 안 한 모델은 거부됨 |
| 4 | 네트워크 | VPN 터널 2개 UP, 시연 EC2 → 내부 ALB, ERP 어댑터 → 시연 ERP, SSM 포트 포워딩 |
| 5 | 배포 경로 | Jenkins가 뜨고, 시험 작업이 IRSA로 ECR에 이미지를 푸시하고, Argo CD가 그 이미지로 테스트 앱 배포 |
| 6 | 운영 | 스케줄(노드 0↔6, RDS·시연 EC2 중지·시작) 수동 실행, CloudTrail 기록, 예산 알림 |
| 7 | 장애 전환(시간이 남으면) | 노드 하나 종료, RDS 강제 전환 후 서비스 유지 |
| 8 | 정리 | `terraform destroy` 후 콘솔에 NAT·EIP·EBS·로드 밸런서·VPN·RDS 스냅샷·로그 그룹이 남지 않음 |

## 권한 목록 뽑기

점검이 끝나면 IAM Access Analyzer의 정책 생성 기능으로 CloudTrail 기록에서 실제로 쓴 권한을 뽑는다.

- apply 한 사람(IAM 사용자 또는 역할)의 ARN, 점검 시작 시각, 이 레포가 만든 트레일(`venfit-customer-a-trail`)을 넣는다.
- Access Analyzer가 트레일을 읽을 서비스 역할이 필요하다(신뢰 주체 `access-analyzer.amazonaws.com`, 권한 `cloudtrail:GetTrail`, `iam:GenerateServiceLastAccessedDetails`, `iam:GetServiceLastAccessedDetails`, 트레일 버킷 `s3:GetObject`·`s3:ListBucket`). 콘솔에서 처음 생성할 때 만들 수 있다.
- 한계: `iam:PassRole`과 S3 객체 단위 동작(데이터 이벤트)은 결과에 나오지 않는다. 손으로 더한다.
- **트레일이 destroy로 지워지기 전에** 뽑는다(destroy 전 16:00).
- 결과는 [required-permissions.md](required-permissions.md)에 정리한다.

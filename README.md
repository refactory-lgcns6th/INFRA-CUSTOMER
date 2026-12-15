# INFRA-CUSTOMER

**사내 설치형 벤핏** 인프라(Terraform). 벤핏은 SaaS가 아니라 고객사 AWS 계정에 설치하는 제품이다.
프로젝트에서는 교육용 AWS 계정을 **고객사 A**로 보고 설치한다(서울 리전, 가용 영역 a·c). 기준 문서는 클라우드 아키텍처 v1.9와 사용 신청서 v4다.

- 거래 내용은 고객사 밖으로 나가지 않는다. 중앙에는 관리자가 승인한 신호(사업자번호, 품목)만 올라간다.
- 벤핏 중앙 서버 인프라는 [INFRA-CENTRAL](https://github.com/refactory-lgcns6th/INFRA-CENTRAL)에 있고, 두 레포는 서로 참조하지 않는다. 연결은 항상 고객사가 먼저 중앙 배포 API(HTTPS)를 부르는 것뿐이다.
- 입구는 **내부 ALB 하나**다. 사용자는 사내망에서 VPN을 거쳐 들어온다. 고객사 ERP와 회사 SSO는 온프레미스에 있고 Site-to-Site VPN으로 잇는다.

## 만드는 것

| 파일 | 자원 | 비고 |
|---|---|---|
| `network.tf` | VPC: 퍼블릭(NAT 1개만), 프라이빗(EKS 노드·내부 ALB), DB 서브넷. S3 게이트웨이 엔드포인트, 가상 프라이빗 게이트웨이 | 유료 인터페이스 엔드포인트 없음 |
| `vpn.tf` | 고객 게이트웨이, Site-to-Site VPN(정적 경로), 터널 정보 비밀 값 | `enable_vpn`(기본 true) |
| `demo_onprem.tf` | 시연용 온프레미스: VPC, EIP, EC2 t3.medium(strongSwan, 시연 ERP, Keycloak) | `enable_demo_onprem`(기본 true) |
| `eks.tf` | EKS 1.35 + 관리형 노드 그룹(AL2023, Spot t3.large·t3a.large 3대) | 시연 주간만 온디맨드 |
| `eks_addons.tf` | ALB 컨트롤러, External Secrets, EBS CSI + gp3 StorageClass, Argo CD(`argocd`), Jenkins(`cicd`) | `install_k8s_addons = true`일 때 |
| `schedule.tf` | 평일 근무시간 스케줄: 노드 ASG 예약 조정, RDS·시연 EC2 시작·중지 | `enable_work_hours_schedule`(기본 true) |
| `irsa.tf` | 파드별 IAM 역할: 에이전트(Bedrock Haiku 5.5만), 백엔드(SES·SQS·S3), 동기화(S3), EBS CSI, Jenkins 푸시(ECR) | 서비스 계정 `venfit:agent`, `cicd:jenkins-push` 등 |
| `rds.tf` | PostgreSQL 16(pgvector), db.t4g.small, 단일 AZ | 비밀번호는 RDS가 Secrets Manager에 자동 생성 |
| `s3.tf` | `documents`(첨부 파일·메일 원문), `mirror`(중앙 묶음 임시) | 견적서는 버전 보관 |
| `messaging.tf` | SQS(PR 등록 이벤트 + DLQ), SES(견적 메일) 도메인 | 로그인은 고객사 SSO, 시연은 Keycloak |
| `platform.tf` | ECR(backend, frontend, agent, mirror, erp-adapter, crawler), 비밀 값 자리, 로그 그룹(7일), 예산 | `mirror` = 동기화 작업 |
| `bootstrap/` | state 버킷, GitHub OIDC, plan·apply 역할 | IAM 권한 없으면 버킷만 |

클러스터 안에서 도는 것(앱 매니페스트는 이 레포 밖): 웹·백엔드(React·Spring Boot), 에이전트(Python·LangGraph), ERP 어댑터(ERP와 통신하는 유일한 서비스), 웹 탐색, 동기화 작업(`mirror`), Jenkins, Argo CD.
테이블은 여기서 만들지 않는다. 사내 DB 스키마는 BE 레포 마이그레이션이 만든다.

## 처음 시작하는 순서 (계정 권한 확인 뒤)

1. 노트북에 교육용 계정 IAM 사용자를 프로필 `bootcamp`로 등록한다.
2. bootstrap (로컬 state):
   ```
   cd bootstrap
   terraform init
   terraform apply -var aws_profile=bootcamp
   # IAM 역할·OIDC 생성 권한이 없으면:
   terraform apply -var aws_profile=bootcamp -var create_github_roles=false
   ```
3. GitHub 레포 설정 → Variables (역할이 만들어진 경우)
   - 레포 변수: `AWS_REGION`, `TF_STATE_BUCKET`, `AWS_PLAN_ROLE_ARN`, `BUDGET_EMAILS`
   - Environment `customer` 변수: `AWS_APPLY_ROLE_ARN`
4. Bedrock 콘솔에서 Claude Haiku 5.5 사용 신청(Model access)을 한다.
5. 본체 1차 (네트워크, VPN, 시연 온프레미스, 클러스터, RDS, 스케줄):
   ```
   cp backend.hcl.example backend.hcl
   cp terraform.tfvars.example terraform.tfvars
   terraform init -backend-config=backend.hcl
   terraform apply
   ```
   IAM 역할을 만들 수 없는 계정이면 `enable_work_hours_schedule = false`(아래 "운영 시간" 참고).
6. 본체 2차: `terraform.tfvars`에 `install_k8s_addons = true` → `terraform apply` (ALB 컨트롤러, External Secrets, EBS CSI, Argo CD, Jenkins)
7. `terraform output kubeconfig_command`로 kubectl 연결.
8. 비밀 값 넣기(콘솔이나 CLI): `venfit-customer-a/erp`, `central`, `web-search`
9. VPN 터널 확인: VPC 콘솔 → Site-to-Site VPN 연결에서 터널 1이 UP인지 본다(근무시간에만, 시연 EC2가 켜져 있을 때).
10. Billing 콘솔에서 비용 할당 태그 `Component`를 활성화한다(아래 "비용").

## 배포 흐름과 클러스터 도구

- 앱: GitHub → Jenkins(EKS `cicd`) → ECR → Argo CD(EKS `argocd`, GitOps) → EKS
- Jenkins 컨트롤러는 executor 0으로 두고, 빌드는 kubernetes 플러그인이 필요할 때 에이전트 파드로 띄운다. 에이전트 서비스 계정 `cicd:jenkins-push`는 벤핏 앱 ECR 저장소에만 푸시할 수 있다. 컨트롤러 데이터는 gp3 10Gi 볼륨.
- Argo CD·Jenkins 화면은 ClusterIP라 밖에서 바로 열 수 없다. `kubectl port-forward`로 연다.
  ```
  kubectl -n argocd port-forward svc/argo-cd-argocd-server 8080:80
  kubectl -n cicd port-forward svc/jenkins 8081:8080
  ```
- Jenkinsfile, Argo CD 로그인·앱 등록은 이 레포 범위 밖이다.

## LLM (Bedrock)

- Claude Haiku 5.5만 쓴다(`bedrock_model_ids`, 기본 `anthropic.claude-haiku-5-5`). 모델 실험은 로컬에서 하고, AWS에서는 통합 테스트·시연·비용 측정만 한다.
- 서울 리전은 Claude를 **Global 추론 프로필로만** 제공한다. 앱은 모델 ID로 `global.anthropic.claude-haiku-5-5`를 쓴다(`bedrock-runtime`).
- 에이전트 역할은 그 추론 프로필과, 그 프로필을 거친 기반 모델 호출만 할 수 있다(AWS Global cross-Region inference IAM 예시와 같은 3단계).
- Bedrock 콘솔에서 이 모델의 사용 신청(Model access)을 먼저 해야 한다.

## 온프레미스 연결 (Site-to-Site VPN)

- 고객사 ERP와 회사 SSO는 온프레미스에 있고, 가상 프라이빗 게이트웨이 + Site-to-Site VPN(정적 경로)으로 연결한다. 프라이빗 라우팅 테이블에 경로가 전파된다.
- 실제 고객사: `customer_gateway_ip`에 고객사 장비 공인 IP를 넣고 `enable_demo_onprem = false`.
- 시연: `customer_gateway_ip`를 비워 두면 같은 계정의 시연용 VPC(`onprem_cidr`, 기본 10.40.0.0/16)에 EC2 t3.medium(Ubuntu 24.04) 1대를 만든다.
  - 첫 부팅 때 Secrets Manager `venfit-customer-a/vpn`에서 터널 주소와 키를 읽어 strongSwan을 설정한다. 터널 1을 쓰고 터널 2는 대기한다.
  - docker compose로 시연용 ERP(`demo_erp_image`, 포트 8765)와 Keycloak(포트 8080, 개발 모드)을 띄운다. Keycloak 관리자 비밀번호도 같은 비밀 값(`keycloak_admin_password`)에 있다.
  - 보안 그룹: VPN 터널 바깥 주소 2개에서 오는 UDP 500·4500과 ESP만 받는다. ERP·Keycloak 포트는 고객사 VPC 대역에서만. SSH는 열지 않는다.
  - 설치 로그: 인스턴스의 `/var/log/venfit-demo-onprem.log`
- **VPN 사전 공유 키는 AWS가 만들고 Secrets Manager에 넣는다. 이 키와 Keycloak 관리자 비밀번호는 Terraform state에도 평문으로 남는다.** state 버킷 접근 권한을 좁게 유지한다.

## 운영 시간 (신청서 v4)

- 노드, RDS, 시연 EC2는 **평일 09:00~18:00(Asia/Seoul)에만** 켠다. 밤·주말에는 노드 0대, RDS 중지, 시연 EC2 중지.
  - 노드: 평일 08:50 desired 3, 18:00 desired 0 (ASG 예약 조정)
  - RDS·시연 EC2: 평일 08:40 시작, 18:00 중지 (EventBridge Scheduler)
- EKS 컨트롤 플레인, NAT, ALB, VPN은 12/21~1/22 동안 계속 켜 둔다.
- **공휴일(12/25, 1/1)에도 스케줄은 그대로 돈다.** 그날은 아침에 사람이 끈다.
  ```
  aws autoscaling set-desired-capacity --auto-scaling-group-name <ASG 이름> --desired-capacity 0
  aws rds stop-db-instance --db-instance-identifier venfit-customer-a-db
  ```
- 중지한 RDS는 7일이 지나면 AWS가 자동으로 다시 켠다. 평일 스케줄이 돌면 문제없지만, 연휴처럼 길게 끌 때는 확인한다.
- 노드는 Spot(`t3.large`, `t3a.large`)으로 운영한다. **시연 주간(1/19~1/22)에만** `terraform.tfvars`에서 `node_capacity_type = "ON_DEMAND"`로 바꿔 apply한다.
  - **이 값을 바꾸면 노드 그룹이 새로 만들어진다**(기존 노드를 지우고 교체). 근무시간 전에 바꾸고, 시연 주간이 끝나면 `SPOT`으로 되돌린다.
  - 노드 그룹 ASG가 a·c 두 AZ에 고르게 나눠 3대를 2대·1대로 띄운다. 어느 AZ가 2대가 될지는 정할 수 없다.

### 스케줄러 IAM 역할을 만들 수 없을 때

교육용 계정에서 IAM 역할 생성 권한이 없을 수 있다(12/20 확인 예정). 그때는 `enable_work_hours_schedule = false`로 두고 아래 중 하나로 대신한다.

- GitHub Actions 예약 워크플로(`schedule:` cron, UTC 기준)에서 위 aws CLI 명령을 실행한다. 이 경우에도 그 워크플로가 쓸 자격 증명이 필요하다.
- 사람이 아침·저녁에 위 명령을 직접 실행한다.

## GitHub 설정 (현재)

- Environment `customer`: main 브랜치에서만 배포 가능. apply 역할은 이 Environment에서만 쓸 수 있다(OIDC 조건).
- apply는 main 병합 후 Actions → terraform → **Run workflow**를 직접 눌렀을 때만 돈다.
- 비공개 레포라 지금 org 요금제(무료)에서는 브랜치 보호와 Environment 승인자 지정이 적용되지 않는다. 레포를 public으로 바꾸거나 Team 요금제가 되면 켠다.

## 계정 연결 전에도 되는 것

PR마다 `terraform fmt`, `validate`, `tflint`가 돈다(AWS 접속 없음). plan·apply 작업은 변수가 비어 있으면 건너뛴다.

## 비용

- 기준: **사용 신청서 v4, 313.49 USD.** 운영 시간 규칙을 지켜야 이 금액에 맞는다.
  - 평일 09:00~18:00에만: 노드, RDS, 시연 EC2 (`schedule.tf`가 자동으로 켜고 끈다)
  - 12/21~1/22 동안 계속: EKS 컨트롤 플레인(1.35, 표준 지원 0.10 USD/시간), NAT, 내부 ALB, Site-to-Site VPN
  - 공휴일(12/25, 1/1)은 사람이 끈다
- 월 예산 경보: `budget_limit_usd`(기본 200 USD). 실제 80%, 예측 100%를 넘으면 `budget_emails`로 메일이 간다.
- 로그 보관은 7일(`log_retention_days`).
- **서비스별 실제 비용 재기:** 주요 자원에 `Component` 태그를 붙였다.

  | 값 | 자원 |
  |---|---|
  | `eks` | EKS 클러스터, 관리형 애드온 |
  | `nodes` | 노드 그룹, 노드 EC2·EBS |
  | `nat` | NAT 게이트웨이와 그 EIP |
  | `alb` | ALB 컨트롤러가 만드는 ALB·대상 그룹(`defaultTags`) |
  | `vpn` | 가상 프라이빗 게이트웨이, 고객 게이트웨이, VPN 연결 |
  | `rds` | RDS, DB 보안 그룹 |
  | `demo-onprem` | 시연용 VPC, EIP, EC2와 그 디스크 |
  | `storage` | S3, ECR, Secrets Manager, CloudWatch 로그, gp3 볼륨(Jenkins) |
  | `messaging` | SQS, SES |

  - 태그는 **Billing 콘솔 → 비용 할당 태그(Cost allocation tags)에서 `Component`를 직접 활성화해야** Cost Explorer에 나온다. 활성화한 뒤 반영까지 최대 24시간 걸리고, 활성화 이전 비용에는 붙지 않는다. 첫 apply 직후에 켠다.
  - Bedrock 호출 비용은 태그가 아니라 Cost Explorer의 서비스(Amazon Bedrock)로 본다.
- 끝나면 `db_deletion_protection = false` → `terraform destroy`.

## 지킬 것

- `*.tfvars`, `backend.hcl`, `*.tfstate`는 커밋하지 않는다.
- 비밀 값(ERP 키, 중앙 배포 API 키, 웹 검색 키)은 Secrets Manager에만 넣는다.
- 에이전트는 ERP·메일·DB·웹을 직접 부르지 않는다. 권한은 백엔드 역할에만 준다.

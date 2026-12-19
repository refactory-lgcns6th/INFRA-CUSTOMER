# venfit-infra-customer

**사내 설치형 벤핏** 인프라(Terraform). 벤핏은 SaaS가 아니라 고객사 AWS 계정에 설치하는 제품이다.
프로젝트에서는 교육용 AWS 계정을 **고객사 A**로 보고 설치한다(서울 리전, 가용 영역 a·b·c). 기준 문서는 **클라우드 아키텍처 v2.6, 사용 신청서 v17(264.44 USD), 작업 지시 v8(2026-12-19 결정: Aurora 3개·Elasticsearch, Redis 대신 Valkey)**이다. AWS는 **1/12~1/22에만** 쓰고 1/23에 전부 지운다.

- 거래 내용은 고객사 밖으로 나가지 않는다. 중앙에는 관리자가 승인한 신호(사업자번호, 품목)만 올라간다.
- 벤핏 중앙 서버 인프라는 [venfit-infra-central](https://github.com/refactory-lgcns6th/venfit-infra-central)에 있고, 두 레포는 서로 참조하지 않는다. 연결은 항상 고객사가 먼저 중앙 배포 API(HTTPS)를 부르는 것뿐이다.
- 입구는 **내부 ALB 하나**다. 사용자는 사내망에서 VPN을 거쳐 들어온다. 고객사 ERP와 회사 SSO는 온프레미스에 있고 Site-to-Site VPN으로 잇는다.

## 만드는 것

| 파일 | 자원 | 비고 |
|---|---|---|
| `network.tf` | VPC: 가용 영역 a·b·c마다 퍼블릭(NAT, 영역마다 1개), 프라이빗(EKS 노드·내부 ALB), DB 서브넷, 모두 9개. S3 게이트웨이 엔드포인트, 가상 프라이빗 게이트웨이, VPC 흐름 로그 | 유료 인터페이스 엔드포인트 없음 |
| `security.tf` | CloudTrail(S3 + CloudWatch Logs), GuardDuty, AWS Backup(Aurora 클러스터, 보관소 잠금) | 항목별 `enable_*`(기본 true) |
| `alerts.tf` | GuardDuty 탐지(심각도 7 이상)·Backup 실패 → EventBridge API 대상 → Slack 수신 웹훅 | `aws_alert_slack_webhook_url`(tfvars에만, 비우면 안 만듦) |
| `vpn.tf` | 고객 게이트웨이, Site-to-Site VPN(정적 경로), 터널 정보 비밀 값 | `enable_vpn`(기본 true) |
| `demo_onprem.tf` | 시연용 온프레미스: VPC, EIP, EC2 t3.large(strongSwan + ERP 2종 + Keycloak + 메일 서버), 시연용 비밀 값. 팀원은 SSM 포트 포워딩으로 접속 | `enable_demo_onprem`(기본 true) |
| `eks.tf` | EKS 1.35(VPC CNI 네트워크 정책 켬) + 관리형 노드 그룹(AL2023, t3.large 6대, 영역마다 2대. 1/12~1/15 Spot, 1/16~1/22 온디맨드) | 3개 영역 이중화(`nat_per_az` 기본 true, Aurora `db_reader_count` 기본 2) |
| `eks_addons.tf` | ALB 컨트롤러, External Secrets, EBS CSI + gp3 StorageClass, Argo CD(`argocd`), Jenkins(`cicd`) | `install_k8s_addons = true`일 때 |
| `schedule.tf` | 평일 근무시간 스케줄: 노드 ASG 예약 조정, Aurora 클러스터·시연 EC2 시작·중지 | `enable_work_hours_schedule`(기본 true) |
| `irsa.tf` | 파드별 IAM 역할: 에이전트(Bedrock Haiku 5.5만), 백엔드(SQS·S3·감사 로그), 동기화(S3), Elasticsearch 스냅샷(S3), Grafana(CloudWatch 지표), 네임스페이스별 비밀 값 읽기, EBS CSI, Jenkins 푸시(ECR·SBOM) | 아래 "네임스페이스와 서비스 계정" |
| `aurora.tf` | Aurora PostgreSQL 16.16(pgvector), db.t4g.medium 3개: writer(a)·reader(b)·reader(c). 저장소는 3개 영역 자동 복제, writer가 죽으면 reader가 승격 | 비밀번호는 RDS가 Secrets Manager에 자동 생성. 주소는 비밀 값 `db-endpoints`(`host_writer`, `host_reader`) |
| `s3.tf` | `documents`(첨부 파일·메일 원문), `mirror`(중앙 묶음 임시), `audit`(앱 감사 로그), `es-snapshots`(Elasticsearch 스냅샷, 30일), `sbom` | documents·audit·sbom은 버전 보관 |
| `messaging.tf` | SQS(PR 등록 이벤트 + DLQ) | 로그인은 고객사 SSO(시연 Keycloak), 메일은 고객사 메일 시스템(시연 EC2 메일 서버). Cognito·SES 없음 |
| `platform.tf` | ECR(backend, frontend, agent, mirror, erp-adapter, crawler), 비밀 값 자리(erp, central, web-search, slack, slack-deploy), Grafana 관리자 비밀 값(`grafana-admin`, 무작위 비밀번호), 예산(240 USD), PriorityClass 2개 | `mirror` = 동기화 작업 |
| `bootstrap/` | state 버킷, GitHub OIDC, plan·apply 역할. 사전 점검만 권한 목록용 추적·Access Analyzer 역할(`create_precheck_trail`, `precheck_trail.tf`) | IAM 권한 없으면 버킷만 |

클러스터 안에서 도는 것(앱 매니페스트는 이 레포 밖, Argo CD로 배포): 웹·백엔드(React·Spring Boot), 에이전트(Python·LangGraph), ERP 어댑터(온프레미스와 통신하는 유일한 서비스), Valkey(Redis 대체, 파드 1개, 영구 저장 없음), 웹 탐색, 동기화 작업(`mirror`), Jenkins, Argo CD, 관측(Fluent Bit·Elasticsearch·Kibana·Grafana·Phoenix), 점검(Falco·Trivy Operator).
테이블은 여기서 만들지 않는다. 사내 DB 스키마는 BE 레포 마이그레이션이 만든다.

## 처음 시작하는 순서

날짜별 점검표는 [docs/runbook.md](docs/runbook.md), 사전 점검(12/22)은 [docs/precheck.md](docs/precheck.md), 신청서 v17과 맞춰 볼 사용량 표는 [docs/cost-check.md](docs/cost-check.md), 노드 패치 주기는 [docs/node-patching.md](docs/node-patching.md)에 있다.

**사전 점검(개인 계정)과 본 배포(교육용 계정)는 같은 코드·같은 스크립트로 한다.** 환경마다 설정 파일만 다르다(예시만 커밋).

| 환경 | tfvars | backend | 언제 |
|---|---|---|---|
| `precheck` | `envs/precheck.tfvars` | `backend.precheck.hcl` | 12/22 하루(만들고 같은 날 지움) |
| `edu` | `envs/edu.tfvars` | `backend.edu.hcl` | 1/12 ~ 1/23 |

```
cp envs/<환경>.tfvars.example envs/<환경>.tfvars   # TODO(사람) 칸을 채운다
export AWS_PROFILE=<프로필>
make precheck-preflight  ENV=<환경>   # 00 조회만: 자격 증명, 한도, 영역, Bedrock, CLI
make precheck-bootstrap  ENV=<환경>   # 10 (사전 점검) 추적·Access Analyzer 역할 먼저, state 버킷 + backend.<환경>.hcl
make precheck-apply      ENV=<환경>   # 20 1차(클러스터) -> 2차(애드온) -> 다시 plan(변경 0)
make precheck-verify     ENV=<환경>   # 30 노드·IRSA·네트워크·배포 경로·운영 확인
make precheck-failover   ENV=edu      # 40 장애 전환(1/12~1/16 교육용 계정에서만)
make precheck-link       ENV=<환경>   # 50 중앙 배포 API 연결 시험(중앙 값은 실행할 때 입력, docs/precheck.md)
make precheck-permissions ENV=<환경>  # 80 실제로 쓴 권한 뽑기(destroy 전에)
make precheck-destroy    ENV=<환경>   # 90 로드 밸런서·볼륨 먼저, 그다음 terraform destroy
make precheck-leftovers  ENV=<환경>   # 99 사전 점검 추적·역할 지우기 + 남은 유료 자원 찾기
```

- 모든 스크립트는 시작할 때 프로필과 계정 ID를 보여 주고 "이 계정이 맞습니까?"를 묻는다. `DRY_RUN=1`을 붙이면 실행할 명령만 출력한다(AWS 접속 없음).
- 교육용 계정에서 GitHub Actions로 plan·apply 하려면 bootstrap이 만든 역할을 GitHub 레포 변수에 넣는다: `AWS_REGION`, `TF_STATE_BUCKET`, `AWS_PLAN_ROLE_ARN`, `BUDGET_EMAILS`, Environment `customer`의 `AWS_APPLY_ROLE_ARN`. IAM 역할을 만들 수 없는 계정이면 bootstrap은 `-var create_github_roles=false`, 본체는 `enable_work_hours_schedule = false`(아래 "운영 시간").
- apply 뒤에 사람이 할 일:
  - Billing 콘솔에서 비용 할당 태그 `Component`를 활성화한다(아래 "비용").
  - 비밀 값 넣기(콘솔이나 CLI): `venfit-customer-a/erp`(시연이면 아래 "벤핏(BE) 연결 값"), `central`, `web-search`, `slack`
  - VPN 터널 확인: VPC 콘솔 → Site-to-Site VPN 연결에서 터널이 UP인지 본다(근무시간에만, 시연 EC2가 켜져 있을 때).
- 1/15(금) 18:00 노드가 0대가 된 뒤 `node_capacity_type = "ON_DEMAND"` → PR에서 plan 확인 → 사람이 apply(아래 "Spot → 온디맨드 전환"). 1/23에 전체 삭제한다.
- 모든 변수 설명은 `terraform.tfvars.example`과 `variables.tf`에 있다.

## 네임스페이스와 서비스 계정 (아키텍처 v2.0)

네임스페이스는 바깥으로 나가는 통신 규칙이 같은 것끼리 묶는다. 앱 배포 설정은 아래 이름을 그대로 쓴다(`terraform output namespaces`, `irsa_role_arns`, `secret_reader_role_arns`).

| 네임스페이스 | 워크로드 | 서비스 계정 → AWS 권한 | 비밀 값(secret-reader) |
|---|---|---|---|
| `venfit-app` | 웹·백엔드, 동기화 작업, 이벤트 처리기, 스케줄러 | `backend`·`event-handler`·`scheduler` → SQS, S3 documents, audit(쓰기만) / `mirror` → S3 mirror | `central`, DB 관리자 비밀 값, `db-endpoints`, `valkey` |
| `venfit-erp` | ERP 어댑터 | 없음 | `erp` |
| `venfit-agent` | 에이전트, Valkey | `agent` → Bedrock | `valkey`(Valkey 비밀번호만) |
| `venfit-crawl` | 웹 탐색 | 없음 | `web-search` |
| `observability` | Fluent Bit, Elasticsearch·Kibana(ECK), Grafana, Phoenix, Falco, Trivy Operator | `elasticsearch` → S3 es-snapshots / `grafana` → CloudWatch 지표 읽기 | `slack`, `grafana-admin` |
| `cicd` | Jenkins | `jenkins-push` → 앱 ECR 푸시, S3 sbom(쓰기만) | — |

- v2.0 그림의 "관측" 네임스페이스는 쿠버네티스 이름 규칙(영문 소문자) 때문에 `observability`로 쓴다.
- **비밀 값은 네임스페이스마다 자기 것만 읽는다.** External Secrets 컨트롤러에는 AWS 권한이 없다. 네임스페이스마다 서비스 계정 `secret-reader`(역할 주석 `eks.amazonaws.com/role-arn`)와 `SecretStore`를 만든다.
  ```yaml
  apiVersion: external-secrets.io/v1
  kind: SecretStore
  metadata:
    name: aws
    namespace: venfit-erp
  spec:
    provider:
      aws:
        service: SecretsManager
        region: ap-northeast-2
        auth:
          jwt:
            serviceAccountRef:
              name: secret-reader
  ```
  `ClusterSecretStore`는 쓰지 않는다.
- **네트워크 정책:** VPC CNI의 네트워크 정책 기능을 켰다. 정책(`NetworkPolicy`)은 앱 배포 설정에서 만든다. 기준: 네임스페이스마다 기본 거부, 온프레미스 대역(`onprem_cidr`)으로는 `venfit-erp`만, `venfit-crawl`은 VPC 내부·온프레미스·메타데이터 주소(169.254.169.254) 차단.
- 앱 로그는 CloudWatch가 아니라 클러스터 안 Elasticsearch(ECK 3노드, 영역마다 1, 30일)에 둔다. 스냅샷은 S3 `es-snapshots`(30일). ES는 업체 검색(BM25 + 벡터)도 맡고, 원본은 Aurora라 다시 만들 수 있는 사본이다. ECK 오퍼레이터는 이 레포(`eks_addons.tf`, `elastic-system`), Elasticsearch·Kibana는 venfit-deploy가 배포한다. CloudWatch에는 AWS 로그(VPC 흐름 로그, EKS 제어부, CloudTrail)만 쌓는다.
- Phoenix 추적 기록은 Aurora 안 별도 DB에 둔다(앱 마이그레이션).

## 배포 흐름과 클러스터 도구

- 앱: GitHub → Jenkins(EKS `cicd`) → ECR → Argo CD(EKS `argocd`, GitOps) → EKS
- Argo CD가 지켜보는 배포 레포는 [venfit-deploy](https://github.com/refactory-lgcns6th/venfit-deploy)(공개)다. 앱 배포 설정, 네임스페이스, 서비스 계정(IRSA 역할 주석), `SecretStore`를 거기에 둔다. Jenkins는 빌드 뒤 그 레포의 이미지 태그를 바꾼다.
- Jenkins 컨트롤러는 executor 0으로 두고, 빌드는 kubernetes 플러그인이 필요할 때 에이전트 파드로 띄운다. 에이전트 서비스 계정 `cicd:jenkins-push`는 벤핏 앱 ECR 저장소에만 푸시할 수 있다(장기 액세스 키 없음, IRSA).
  - **동시 빌드는 1개**(`agent.containerCap = 1`). 노드 메모리를 지키려는 것이다.
  - 컨트롤러·에이전트 모두 PriorityClass `venfit-platform`. 업무 파드(라벨 `venfit.io/tier: business`)가 있는 노드는 가능하면 피한다(podAntiAffinity).
  - 컨트롤러 데이터는 gp3 10Gi 볼륨. **EBS 볼륨은 처음 만든 영역에 묶이므로 컨트롤러는 그 영역 노드에만 뜬다.** 그 영역이 멈추면 Jenkins도 멈춘다(업무 서비스에는 영향 없음).
  - AWS를 쓰는 1/12부터 자동 CI가 돈다. 그 전에는 각자 노트북에서 빌드·E2E를 한다.
- Argo CD도 PriorityClass `venfit-platform`(`global.priorityClassName`).
- 이미지는 Jenkins 파드 틀 두 개로 만든다. `venfit-build`(AWS 권한 없음: Semgrep, Trivy, BuildKit rootless 빌드, 게이트)가 이미지 파일을 만들고, `venfit-push`(IRSA `jenkins-push`만)가 ECR에 올려 다이제스트를 남긴다. Jenkinsfile 예시와 결정 이유는 [docs/ci-build.md](docs/ci-build.md).
- Argo CD·Jenkins 화면은 ClusterIP라 밖에서 바로 열 수 없다. `kubectl port-forward`로 연다.
  ```
  kubectl -n argocd port-forward svc/argo-cd-argocd-server 8080:80
  kubectl -n cicd port-forward svc/jenkins 8081:8080
  ```
- Jenkinsfile, Argo CD 로그인·앱 등록은 이 레포 범위 밖이다.

## LLM (Bedrock, 아키텍처 v2.0)

- 기본 모델은 **Claude Haiku 5.5**. 판단이 어려운 단계(예: 판정이 애매할 때)에서만 상위 모델로 올린다. "단계 → 모델" 표와 올리는 조건은 에이전트 앱 설정에 둔다. 모델을 바꿀 때 코드는 고치지 않는다.
- 에이전트 역할만 Bedrock을 부를 수 있고, 아래 변수에 넣은 모델만 IAM에서 허용한다(허용 안 한 모델은 거부).

| 변수 | 무엇 | 기본 |
|---|---|---|
| `bedrock_inference_mode` | `global`: Global 교차 리전 추론 프로필로 부른다. `regional`: 서울 리전 안에서만 처리한다(국내 처리, 기능명세서 SYS-12) | `"global"` |
| `bedrock_model_ids` | 부를 모델. 상위 모델(예: `anthropic.claude-sonnet-5-5`)은 여기에 더한다 | `["anthropic.claude-haiku-5-5"]` |
| `bedrock_fallback_model_ids` | 장애 때 쓸 대체 모델(기능명세서 SYS-10). 미리 검증한 모델만 넣는다. 허용 목록에 합쳐진다 | `[]` |
| `enable_bedrock_app_profiles` | 모델마다 애플리케이션 추론 프로필(태그 `Component = bedrock`, `Model = <ID>`) | `true` |

- **`global`(기본):** 서울에서 Haiku 5.5는 Global 프로필(`global.anthropic.claude-haiku-5-5`)로만 부를 수 있어 요청이 해외 리전에서 처리될 수 있다(AWS 모델 카드: 서울 In-Region·Geo 미지원, Global 지원, 2026-12-17 확인). 호출은 고객사 계정 안에서 하고, Bedrock은 입력을 저장하거나 학습에 쓰지 않는다.
- **결정(2026-12-17): 이 프로젝트는 Haiku 5.5를 쓰므로 `global`로 간다.** `regional`은 국내 처리가 필요한 고객사를 위해 선택지로만 남긴다.
- **`regional`(국내 처리):** 서울 리전 안 기반 모델 ARN만 허용하고 다른 리전으로 나가는 프로필은 허용하지 않는다.
  - **Haiku 5.5는 서울 리전 안 호출이 안 된다.** `regional`로 바꾸면 `bedrock_model_ids`도 서울 리전 안 호출을 지원하는 모델로 바꿔야 한다.
  - AWS 모델별 리전 표에 서울 리전 안 지원으로 나오는 Claude 모델은 Sonnet 5·Opus 5뿐이다. 그런데 같은 모델 카드의 엔드포인트 표는 "N/A"라 쓰게 되면 **계정에서 실제 호출로 먼저 확인한다**(이번 사전 점검 범위 밖).
  - 예: `bedrock_inference_mode = "regional"`, `bedrock_model_ids = ["anthropic.claude-sonnet-5"]`
- **대체 모델:** 같은 모드로 부를 수 있는 모델만 넣는다(global이면 global 프로필이 있는 모델).
- 애플리케이션 추론 프로필을 만드는 권한(`bedrock:CreateInferenceProfile`, `bedrock:TagResource`)은 인프라 apply 역할(bootstrap, AdministratorAccess)에 들어 있다. 교육용 계정에서 apply 하는 사람의 권한이 좁으면 `docs/required-permissions.md`에 적어 요청한다.
- **비용 구분:** 앱은 모델 ID 대신 `terraform output bedrock_app_profile_arns`의 ARN을 `modelId`로 넘긴다. 그래야 Cost Explorer에서 모델별 비용이 태그로 나뉜다. 상위 모델은 앱의 호출 비율 상한과 예산 경보로 관리한다.
- **확인 필요:** Global 프로필을 복사한 애플리케이션 추론 프로필을 부를 때 필요한 IAM 예시가 AWS 문서에 없다. 지금은 프로필 ARN과 기반 모델(프로필 조건)을 함께 허용했다. 계정 연결 뒤 실제 호출로 확인한다.
- 모델 실험은 로컬에서 하고, AWS에서는 통합 테스트·시연·비용 측정만 한다. Bedrock 콘솔에서 쓸 모델의 사용 신청(Model access)을 먼저 한다.

## 보안 · 복구 · 보존 (아키텍처 v2.2)

| 구성 | 하는 일 | 변수 |
|---|---|---|
| CloudTrail | 다중 리전 트레일, 관리 이벤트만. S3(`venfit-customer-a-cloudtrail-<계정>`, 1년)에 보관하고 CloudWatch Logs(`/venfit-customer-a/cloudtrail`, 30일)에도 보낸다. 로그 파일 무결성 검증 켬 | `enable_cloudtrail`, `cloudtrail_s3_retention_days` |
| GuardDuty | 위협 탐지. 보호 기능은 계정 기본값을 따른다 | `enable_guardduty` |
| AWS Backup | Aurora 클러스터를 평일 12:00(KST)에 백업, 7일 보관. 보관소 잠금(거버넌스 모드)으로 보관 기간 안에는 지울 수 없다 | `enable_backup`, `backup_retention_days` |
| VPC 흐름 로그 | 모든 트래픽, 10분 단위 → CloudWatch Logs(30일) | `enable_flow_logs` |
| EKS 제어부 로그 | audit·api·authenticator → CloudWatch Logs(30일) | `log_retention_days` |

- CloudTrail, 흐름 로그, Backup은 서비스용 IAM 역할을 만든다. 역할을 만들 수 없는 계정이면 해당 `enable_*`를 `false`로 둔다.
- 계정에 탐지기나 조직 트레일이 이미 있으면 GuardDuty는 끄고, CloudTrail은 중복 비용(두 번째 트레일의 관리 이벤트는 유료)을 확인한다.
- AWS 이벤트 알림: GuardDuty 탐지(`guardduty_alert_min_severity`, 기본 7 = 높음 이상)와 Backup 작업 실패·중단·만료를 EventBridge가 Slack 수신 웹훅으로 바로 보낸다(`alerts.tf`, Lambda·SNS 없음). 웹훅 주소는 `envs/<환경>.tfvars`의 `aws_alert_slack_webhook_url`에만 둔다.
- 배포 알림: Argo CD 알림 컨트롤러가 배포 완료·동기화 실패·Degraded를 Slack 채널 `argocd_slack_channel`로 보낸다. 봇 토큰(`chat:write`)은 비밀 값 `slack-deploy`의 JSON 키 `slack-token`, venfit-deploy가 `argocd` 네임스페이스로 가져온다.
- 앱 경보(오류율 등)는 Grafana가 비밀 값 `slack`으로 보낸다(venfit-deploy).
- 하지 않는 것: Network Firewall, WAF(입구가 내부 ALB), SIEM.

보존 기간 (요구사항 NFR-RET-001·ISO-001의 가정값):

| 무엇 | 기간 | 어디서 정하나 |
|---|---|---|
| 운영 로그: CloudWatch Logs(흐름 로그, EKS 제어부, CloudTrail 사본), 앱 로그(Elasticsearch) | 30일 | `log_retention_days`, ES 수명 주기(venfit-deploy), 스냅샷 `es_snapshot_retention_days` |
| 감사·보안 로그: CloudTrail S3, 앱 감사 로그 S3(`audit`) | 1년 | `cloudtrail_s3_retention_days`, `audit_retention_days` |
| Aurora 자동 백업(시점 복구) | 7일 | `aurora.tf`, AWS Backup은 `backup_retention_days` |

- 감사·보안 로그 버킷은 버킷 정책으로 **앱 역할(IRSA 역할 전부)의 삭제·수명 주기·버킷 정책 변경을 명시적으로 거부**한다. 지우는 것은 수명 주기(1년)뿐이다.
- 복구 목표: RTO 4시간, RPO 1시간. Aurora는 연속 백업으로 시점 복구가 되므로 RPO 1시간을 맞춘다. 영역 장애는 reader 승격(30초 안팎)으로 넘긴다. 데이터 손상 복구(새 클러스터로 시점 복구 → 앱 연결 주소 변경)는 사람이 한다.

나중 작업(이 레포에서 하지 않음): 쿠버네티스 NetworkPolicy. 외부로는 공공데이터포털(국세청 사업자 조회)만 열고, 온프레미스 대역(`onprem_cidr`)은 ERP 어댑터(`venfit-erp`)만 나가게 한다. VPC CNI의 NetworkPolicy 기능은 이미 켜 두었다.

## 온프레미스 연결 (Site-to-Site VPN)

- 고객사 ERP와 회사 SSO는 온프레미스에 있고, 가상 프라이빗 게이트웨이 + Site-to-Site VPN(정적 경로)으로 연결한다. 프라이빗 라우팅 테이블에 경로가 전파된다.
- 실제 고객사: `customer_gateway_ip`에 고객사 VPN 장비 공인 IP를 넣고 `enable_demo_onprem = false`.
- **VPN 사전 공유 키는 AWS가 만들고 Secrets Manager `venfit-customer-a/vpn`에 넣는다. 이 키는 Terraform state에도 평문으로 남는다.** state 버킷 접근 권한을 좁게 유지한다.

### 시연: 시연용 VPC의 EC2가 고객사 전산실 (아키텍처 v2.2)

같은 계정에 만든 시연용 VPC(`onprem_cidr`, 기본 10.40.0.0/16)가 온프레미스 역할을 한다. EC2 1대(`demo_instance_type`, 기본 t3.large, Ubuntu 24.04, 디스크 gp3 40GB)에 네 가지를 docker compose로 올린다.

- strongSwan: 회사 VPN 장비. EIP가 회사 VPN 장비의 고정 공인 IP 역할을 한다.
- 가상 고객사 ERP 2종: 도담(`dodam`), VDF(`vdf`). **벤핏 하나가 ERP 연동 설정만 바꿔 도담과 VDF를 차례로 시험한다**(벤핏을 두 번 설치하지 않는다).
  - `demo_erp_images`에 이미지를 넣은 회사는 그 이미지를 `demo_erp_ports` 포트로 띄운다.
  - 비워 둔 회사는 [venfit-mock-erp](https://github.com/refactory-lgcns6th/venfit-mock-erp) `mock_companies`(`demo_erp_git_ref` 커밋)에서 그 회사 서비스만 빌드해 띄운다(`demo_erp_seed_data = true`면 시연 데이터 포함).
- Keycloak: 회사 SSO (`keycloak_image`, 기본 26.8.2, `start-dev`).
- 메일 서버: 회사 메일 (`mail_server_image`, 기본 Mailpit v1.35.1). SMTP 1025, 조회 API·웹 화면 8025. 견적 메일은 ERP 어댑터가 VPN 너머 이 서버로 보낸다(SES 없음).

```
EKS(ERP 어댑터) → 가상 프라이빗 게이트웨이 → Site-to-Site VPN → 시연 EC2 (도담 ERP 8201, VDF ERP 8101, Keycloak 8080, 메일 1025·8025)
팀원 노트북 → SSM 포트 포워딩 → 시연 EC2 → VPN → 내부 ALB · Keycloak
```

- 첫 부팅 때 Secrets Manager에서 터널 정보(`venfit-customer-a/vpn`)와 시연용 값(`venfit-customer-a/demo-onprem`)을 읽어 설정한다. ERP를 빌드하면 10분쯤 걸린다. 설치 로그: `/var/log/venfit-demo-onprem.log`
- `venfit-demo-onprem` 비밀 값: Keycloak 관리자 비밀번호(`keycloak_admin_password`), ERP API 키(`vdf_api_key`, `dodam_api_token`). Terraform이 만들고 출력하지 않는다(state에는 남는다). 이미지 방식 ERP에도 같은 이름의 환경 변수(`VDF_API_KEY`, `DODAM_API_TOKEN`)로 넘긴다.
- 밤에 꺼졌다 켜지면 `venfit-demo.service`가 모두 다시 올린다. 메일 서버는 영구 저장을 두지 않아 껐다 켜면 받은 메일이 비워진다.
- 보안 그룹: 터널 주소 2개의 IPsec(UDP 500·4500, ESP), 벤핏 VPC 대역(`vpc_cidr`)에서 오는 도담·VDF ERP API, Keycloak, 메일(SMTP·API)만 받는다. SSH 없음. 직원용 ERP 화면(8200·8100)은 열지 않고 SSM 포트 포워딩으로 본다.
- 인스턴스 역할: `AmazonSSMManagedInstanceCore`(SSM 포트 포워딩), 비밀 값 `vpn`·`demo-onprem` 읽기만.
- EC2에서 strongSwan을 내리면(`sudo systemctl stop strongswan-starter`) ERP·메일 호출이 바로 막힌다. "고객사가 VPN을 끊으면 차단" 장면에 쓴다.
- ERP 버전·이미지, Keycloak·메일 서버 이미지를 바꾸면 시연 EC2가 새로 만들어진다(데이터도 처음부터). EIP는 그대로라 VPN 설정은 바뀌지 않는다.

#### 벤핏(BE) 연결 값

`terraform output demo_onprem_endpoints`에 주소가 모두 나온다(사설 IP라 중지했다 켜도 바뀌지 않는다).

- ERP 연동 설정(비밀 값 `venfit-customer-a/erp`): 도담 `http://<IP>:8201/erp` 또는 VDF `http://<IP>:8101/api` 중 시험할 쪽. API 키는 `venfit-customer-a/demo-onprem`의 `dodam_api_token`·`vdf_api_key`를 옮겨 적는다.
- 메일(SMTP): `<IP>:1025`. 받은 메일은 `http://<IP>:8025`(조회 API·웹 화면)에서 본다.
- Keycloak: `http://<IP>:8080`

#### 팀원 접속: SSM 포트 포워딩

준비: AWS CLI와 [Session Manager 플러그인](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html)을 설치하고, IAM 사용자에게 `ssm:StartSession` 권한이 있어야 한다. 시연 EC2가 켜진 근무시간에만 된다.

```
$ID = terraform output -raw demo_onprem_instance_id

# 벤핏 화면: 내부 ALB (ALB 이름은 앱 Ingress가 만든 뒤 EC2 콘솔 → 로드 밸런서에서 확인)
aws ssm start-session --target $ID --document-name AWS-StartPortForwardingSessionToRemoteHost --parameters "host=<내부 ALB DNS 이름>,portNumber=80,localPortNumber=8000"

# Keycloak 관리 화면 (시연 EC2 자신의 8080)
aws ssm start-session --target $ID --document-name AWS-StartPortForwardingSession --parameters "portNumber=8080,localPortNumber=8080"

# 시연 ERP 직원용 화면: 도담 8200, VDF 8100
aws ssm start-session --target $ID --document-name AWS-StartPortForwardingSession --parameters "portNumber=8200,localPortNumber=8200"

# 시연 메일함(받은 견적 메일): 8025
aws ssm start-session --target $ID --document-name AWS-StartPortForwardingSession --parameters "portNumber=8025,localPortNumber=8025"
```

브라우저에서 `http://localhost:<localPortNumber>`로 연다. 명령 창을 닫으면 연결이 끊긴다.
EC2 셸이 필요하면 `aws ssm start-session --target $ID`.

## 운영 시간

- AWS 사용 기간은 **1/12(화)~1/22(금)**이다. 1/23(토)에 전부 삭제한다. 그 전 개발과 E2E는 각자 노트북에서 docker compose로 한다.
- 노드, Aurora 클러스터, 시연 EC2는 **평일 09:00~18:00(Asia/Seoul)에만** 켠다. 밤·주말에는 노드 0대, Aurora 중지, 시연 EC2 중지.
  - 노드: 평일 08:50 desired 6, 18:00 desired 0 (ASG 예약 조정)
  - Aurora(클러스터 단위)·시연 EC2: 평일 08:40 시작, 18:00 중지 (EventBridge Scheduler)
- EKS 컨트롤 플레인, NAT 3개, ALB, VPN은 1/12~1/22 동안 계속 켜 둔다.
- 이 기간에는 평일 공휴일이 없다. 하루를 통째로 쉬면 아침에 사람이 끈다.
  ```
  aws autoscaling set-desired-capacity --auto-scaling-group-name <ASG 이름> --desired-capacity 0
  aws rds stop-db-cluster --db-cluster-identifier venfit-customer-a-db
  ```
- 중지한 Aurora 클러스터는 7일이 지나면 AWS가 자동으로 다시 켠다. 기간이 11일이라 평일 스케줄이 돌면 문제없다.

### 3개 영역 이중화 (처음부터 켬)

영역 하나가 멈춰도 남은 두 영역이 전부를 받게 처음부터 이중화해 둔다.

| 자원 | 구성 | 끄는 변수 |
|---|---|---|
| 노드 | t3.large 6대, 영역마다 2대. 영역 하나가 멈추면 남은 4대가 전부를 받는다 | `node_desired` |
| NAT | 영역마다 1개(3개, 공인 IP도 3개). 각 영역은 자기 NAT로 나간다 | `nat_per_az = false`(a에 1개) |
| DB | Aurora writer(a) + reader(b, c). writer가 죽으면 reader가 30초 안팎에 승격. 저장소는 3개 영역 자동 복제 | `db_reader_count = 0`(writer 하나) |
| 검색·로그 | Elasticsearch 3노드(영역마다 1, 복제본 1개). venfit-deploy | - |

- 끄는 변수는 사전 점검이나 비용 절감 때만 쓴다. 본 배포는 기본값(켬) 그대로 둔다.
- `terraform output ha_status`로 NAT 개수(3), Aurora 인스턴스 영역(a·b·c), 노드 구매 방식·수(6), 노드 서브넷(영역마다 1개)을 확인한다.

미리 확인 (계정을 받으면, `scripts/precheck/00_preflight.sh`)
- 온디맨드 vCPU 한도 16 이상: 노드 6대 × 2 vCPU = 12 + 시연 EC2 2 = 14. Service Quotas의 "Running On-Demand Standard instances".
- Spot vCPU 한도 12 이상: 노드 6대 × 2. "All Standard Spot Instance Requests".
- EIP 한도(기본 5)가 NAT 3개 + 시연 EC2 1개를 담을 수 있는지.
- a·b·c 모두에서 t3.large를 띄울 수 있는지. 안 되는 영역이 있으면 `azs`에서 그 영역을 d로 바꾼다.

### Spot → 온디맨드 전환 (1/15 금요일 저녁)

- 1/12~1/15는 Spot(`t3.large`, `t3a.large`), 1/16~1/22는 온디맨드로 운영한다.
- **구매 방식이 바뀌면 노드 그룹이 새로 만들어진다**(기존 노드를 지우고 교체). 그래서 노드가 0대인 때 바꾼다.
  1. 1/15(금) 18:00 스케줄이 노드를 0대로 내린 뒤 `envs/edu.tfvars`에 `node_capacity_type = "ON_DEMAND"` → PR에서 plan 확인(노드 그룹 교체) → 사람이 main에서 apply.
  2. 새 노드 그룹이 생기면 ASG 이름이 바뀐다. 스케줄(`aws_autoscaling_schedule`)도 같은 apply에서 새 ASG로 다시 걸린다. plan에 둘 다 나오는지 본다.
  3. 1/18(월) 08:50에 온디맨드 6대가 뜨는지 확인한다.
- Spot을 못 얻은 영역이 있으면 6대가 고르게 나뉘지 않을 수 있다. `kubectl get nodes -L topology.kubernetes.io/zone`으로 본다.

### 장애 전환 시험 (1/12~1/16 중, 사람이 실행)

1. 한 영역(예: a)의 노드 2대를 비운다: `kubectl drain <노드> --ignore-daemonsets --delete-emptydir-data`
2. Aurora writer를 reader로 넘긴다: `aws rds failover-db-cluster --db-cluster-identifier venfit-customer-a-db` (30초 안팎에 화면이 이어지는지 본다)
3. 남은 두 영역만으로 화면과 에이전트가 도는지 확인한 뒤 `kubectl uncordon <노드>`.
4. 걸린 시간(파드 재배치, DB 전환)을 적어 둔다. 복구 목표는 RTO 4시간, RPO 1시간이다.

### 앱 팀에 전달할 것

- **DB 주소 두 개(Aurora).** 비밀 값 `venfit-customer-a/db-endpoints`의 `host_writer`, `host_reader`(비밀번호는 RDS 관리 비밀 값).
  - 쓰기·트랜잭션은 writer 주소를 쓴다. 읽기 전용 조회(목록, 대시보드, 보고서)는 reader 주소를 쓴다. Spring은 `@Transactional(readOnly = true)`로 나눈다. 1단계(1/12)는 writer 주소만 써도 된다.
  - writer가 바뀔 때 몇 초 동안 연결이 끊긴다. 재연결·재시도를 넣고 JVM DNS 캐시 TTL을 짧게(예: 5초) 둔다.
- **업체 검색 인덱스(2단계, 1/12~1/16, 검색 담당).** Elasticsearch(`observability`)에 `ngram`(2~3) 분석기와 `nori`, BM25 필드, `dense_vector`(256차원) kNN을 둔다. 동기화 작업이 Aurora 변경분을 ES에도 넣는다. 늦으면 검색은 기존 방식으로 둔다.
- 앱 배포 설정은 [venfit-deploy](https://github.com/refactory-lgcns6th/venfit-deploy)의 `apps/<앱>/`에 둔다. 이 레포의 이름(네임스페이스, IRSA 역할, 비밀 값, PriorityClass, gp3)을 그대로 쓴다.
- **모든 파드에 requests/limits와 `priorityClassName`을 단다.** PriorityClass는 `install_k8s_addons = true`일 때 이 레포가 만든다.
  - `venfit-business`: 웹·백엔드, 에이전트, ERP 어댑터, 동기화(`mirror`), Valkey
  - `venfit-platform`: Jenkins, Argo CD, 관측(Fluent Bit·Elasticsearch·Kibana·Grafana·Phoenix), 점검(Falco·Trivy Operator)
- 웹·백엔드·에이전트는 `topology.kubernetes.io/zone` 기준 `topologySpreadConstraints`로 영역에 나눈다(영역 하나가 멈춰도 남게).
- **업무 파드에는 라벨 `venfit.io/tier: business`를 단다.** Jenkins가 이 라벨로 업무 서비스와 다른 노드에 뜬다(podAntiAffinity, 이 레포가 설정).
- **Redis 대신 Valkey(작업 지시 v8).** BSD 라이선스라 고객사에 함께 설치하는 제품에 맞고, Redis와 명령·통신 방식이 같다.
  - 클러스터 안 파드 1개(`venfit-agent`), 영구 저장 없음. 대화 작업 메모리·캐시로만 쓰고 키마다 TTL을 둔다. 메모리가 차면 오래된 키부터 지운다(`allkeys-lru`).
  - 클라이언트 라이브러리(Spring Data Redis·Lettuce, redis-py)는 바꾸지 않는다. 주소는 venfit-deploy `apps/valkey/`의 서비스, 비밀번호는 비밀 값 `venfit-customer-a/valkey`의 `password`(에이전트·백엔드 네임스페이스에 ExternalSecret).
  - LangGraph 체크포인터는 `PostgresSaver`(Aurora)를 쓴다. `langgraph-checkpoint-redis`(RedisSaver)는 RedisJSON·RediSearch 모듈이 필요해 기본 Valkey에서 돌지 않는다. 꼭 Valkey에 두려면 `langgraph-checkpoint-aws`의 ValkeySaver를 검토한다.
  - 노트북 docker compose의 Redis 이미지도 `valkey/valkey`(8.1)로 맞춘다.
- **LLM 공급자는 설정 하나로 바꾼다**(예: `LLM_PROVIDER=anthropic|bedrock`).
  - 노트북 E2E: 팀의 Claude API 키(Anthropic API). 키는 노트북 `.env`에만 두고 커밋하지 않는다. Terraform·Secrets Manager·EKS에는 넣지 않는다.
  - AWS(EKS): Bedrock만 쓴다. 모델은 `terraform output bedrock_app_profile_arns`의 ARN으로 부른다. API 키를 쓰지 않는다.
  - 노트북 E2E에는 가상 고객사 데이터만 쓴다. 실제 고객사 데이터는 Bedrock(고객사 계정) 밖으로 나가지 않는다.

### 스케줄러 IAM 역할을 만들 수 없을 때

교육용 계정에서 IAM 역할 생성 권한이 없을 수 있다(12/20 확인 예정). 그때는 `enable_work_hours_schedule = false`로 두고 아래 중 하나로 대신한다.

- GitHub Actions 예약 워크플로(`schedule:` cron, UTC 기준)에서 위 aws CLI 명령을 실행한다. 이 경우에도 그 워크플로가 쓸 자격 증명이 필요하다.
- 사람이 아침·저녁에 위 명령을 직접 실행한다.

## GitHub 설정 (현재)

- Environment `customer`: main 브랜치에서만 배포 가능. apply 역할은 이 Environment에서만 쓸 수 있다(OIDC 조건).
- apply는 main 병합 후 Actions → terraform → **Run workflow**를 직접 눌렀을 때만 돈다.
- **main에는 자동 검사 `check (.)`, `check (bootstrap)`, `security`(보안 설정 검사)가 필수로 걸려 있다**(2026-12-16). 통과하지 않은 PR은 병합할 수 없다. 공개 레포라 무료 요금제에서도 걸 수 있다. 리뷰 승인 필수와 Environment 승인자 지정은 아직 걸지 않았다.
- 배포 레포 venfit-deploy와 venfit-infra-central도 main에 자동 검사가 필수로 걸려 있다.

## 계정 연결 전에도 되는 것

PR마다 `terraform fmt`, `validate`, `tflint`와 보안 설정 검사(Trivy 0.77.0, `security` 작업, HIGH·CRITICAL)가 돈다(AWS 접속 없음). 받아 들이기로 한 보안 항목은 `.trivyignore`에 이유와 함께 적는다. plan·apply 작업은 변수가 비어 있으면 건너뛴다.

## 비용

- 기준: **사용 신청서 v17, 264.44 USD**(1/12~1/22. v16과 금액 같음. v15보다 +25.14: Aurora 3개, ES 디스크, RDS 뺌. Valkey는 클러스터 안 파드라 추가 비용 없음). 운영 시간 규칙을 지켜야 이 금액에 맞는다. 사용량 표는 [docs/cost-check.md](docs/cost-check.md).
  - 평일 09:00~18:00에만: 노드 6대, Aurora db.t4g.medium 3개, 시연 EC2 (`schedule.tf`가 자동으로 켜고 끈다)
  - 1/12~1/22 동안 계속: EKS 컨트롤 플레인(1.35, 표준 지원 0.10 USD/시간), NAT 3개, 내부 ALB, Site-to-Site VPN
  - 노드는 1/12~1/15 Spot, 1/16~1/22 온디맨드
  - 1/23에 전체 삭제한다
- 사전 점검(12/22)은 팀원 개인 계정에서 하루만 만들고 같은 날 지운다(약 7~10 USD, 신청서와 별도). [docs/precheck.md](docs/precheck.md)
- 월 예산 경보: `budget_limit_usd`(기본 270 USD, 신청서 v17). 실제 80%, 예측 100%를 넘으면 `budget_emails`로 메일이 간다.
- 보관: 운영 로그 30일(CloudWatch `log_retention_days`, Elasticsearch), 감사·보안 로그 1년(S3, 앱 역할 삭제 거부). 위 "보안 · 복구 · 보존" 참고.
- **서비스별 실제 비용 재기:** 주요 자원에 `Component` 태그를 붙였다.

  | 값 | 자원 |
  |---|---|
  | `eks` | EKS 클러스터, 관리형 애드온 |
  | `nodes` | 노드 그룹, 노드 EC2·EBS |
  | `nat` | NAT 게이트웨이 3개와 그 EIP |
  | `alb` | ALB 컨트롤러가 만드는 ALB·대상 그룹(`defaultTags`) |
  | `vpn` | 가상 프라이빗 게이트웨이, 고객 게이트웨이, VPN 연결 |
  | `rds` | Aurora 클러스터·인스턴스 3개, DB 보안 그룹, `db-endpoints` 비밀 값 |
  | `demo-onprem` | 시연용 VPC, EIP, EC2와 그 디스크 |
  | `storage` | S3 앱 버킷(documents, mirror, audit, es-snapshots), Secrets Manager, gp3 볼륨 |
  | `ci` | ECR(앱 이미지), S3 `sbom`, Jenkins 볼륨(StorageClass `gp3-ci`) |
  | `messaging` | SQS |
  | `bedrock` | 애플리케이션 추론 프로필(모델별 Bedrock 호출 비용. 태그 `Model`로 모델 구분) |
  | `security` | CloudTrail과 그 S3·로그 그룹, GuardDuty, AWS Backup, VPC 흐름 로그 |

  - 태그는 **Billing 콘솔 → 비용 할당 태그(Cost allocation tags)에서 `Component`를 직접 활성화해야** Cost Explorer에 나온다. 활성화한 뒤 반영까지 최대 24시간 걸리고, 활성화 이전 비용에는 붙지 않는다. 첫 apply 직후에 켠다.
  - Bedrock 호출 비용은 애플리케이션 추론 프로필로 불렀을 때만 `Component = bedrock`·`Model` 태그로 나뉜다. 모델 ID로 직접 부르면 서비스(Amazon Bedrock) 합계로만 보인다.
- **지우기(1/23, 사전 점검은 당일):** 먼저 아래 값으로 apply 한 뒤 `terraform destroy` 한다. 쿠버네티스가 만든 로드 밸런서·볼륨(Ingress·PVC)을 먼저 지워야 VPC가 지워진다(`scripts/precheck/90_destroy.sh`가 순서대로 한다).
  - `db_deletion_protection = false`, `force_destroy_data = true`(S3 객체·ECR 이미지·Backup 복구 지점까지 지움)
  - Backup 보관소 잠금은 **governance 모드가 기본**이다(`backup_vault_lock_mode = "governance"`). 보관 기간(7일) 안에는 복구 지점을 못 지우지만, 권한 있는 사람이 잠금을 풀 수 있어 1/23에 지울 수 있다. `scripts/precheck/90_destroy.sh`가 destroy 전에 잠금 설정만 먼저 지운다(확인 질문). 사전 점검은 처음부터 잠금을 끈다(`enable_backup_vault_lock = false`).
  - **compliance 모드로 바꾸지 않는다.** compliance는 유예 기간(`backup_vault_lock_changeable_days`, 최소 3일)이 지나면 누구도(AWS도) 잠금을 풀 수 없고, 복구 지점이 남은 보관소는 지울 수 없다. 1/12에 걸면 1/23에 보관소를 못 지우고, 복구 지점이 보관 기간 동안 남아 요금이 계속 나온다. 실제 고객사 운영처럼 지우지 않을 계정에서만 검토한다.
  - 비밀 값은 `secret_recovery_window_days`(기본 0)라 바로 지워진다. 같은 이름으로 다시 만들 수 있다.
  - bootstrap의 state 버킷은 `prevent_destroy`라 terraform으로 지워지지 않는다. 마지막에 사람이 비우고 지운다(`scripts/precheck/99_leftovers.sh`가 명령을 알려 준다).

## 지킬 것

- `*.tfvars`, `backend.hcl`·`backend.<환경>.hcl`, `*.tfstate`, `precheck-results/`는 커밋하지 않는다.
- 비밀 값(ERP 키, 중앙 배포 API 키, 웹 검색 키)은 Secrets Manager에만 넣는다.
- 에이전트는 ERP·메일·DB·웹을 직접 부르지 않는다. 권한은 백엔드 역할에만 준다.
- 온프레미스(ERP·메일)로 가는 통신은 ERP 어댑터(`venfit-erp`)만 한다. 견적 메일도 ERP 어댑터가 고객사 메일 서버(SMTP)로 보낸다.

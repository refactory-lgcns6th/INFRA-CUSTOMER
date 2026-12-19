# 사전 점검 (12/22, 팀원 개인 계정에서 하루)

1/12 교육용 계정 본 배포 전에, 같은 코드를 **팀원 개인 계정**에서 만들어 확인하고 **같은 날 전부 지운다**.
개인 계정은 관리자 권한이라, 여기서 실제로 쓴 권한을 뽑아 교육용 계정 권한 요청의 근거로 쓴다([required-permissions.md](required-permissions.md)).

- 비용: 하루 약 7~10 USD(신청서와 별도. Aurora t4g.medium 3개와 ES 디스크로 v15 때보다 조금 늘어난다). 예산 경보는 10 USD.
- GuardDuty는 켜지 않는다(`enable_guardduty = false`).
- 3개 영역·노드 6대·Aurora 3개(writer·reader·reader)·Elasticsearch 3노드는 본 배포와 같게 둔다. Aurora 인스턴스는 writer 다음에 reader를 만들어 apply가 v15 때보다 10~15분 길어질 수 있다.
- 스케줄은 끄고(`enable_work_hours_schedule = false`) 당일 수동으로 시험한다.
- **VPN은 켜고 시험한다**(`enable_vpn = true`). 12/22 계정은 Site-to-Site VPN을 그대로 만들 수 있다(계정 주인이 12/18 서울 리전 dry-run으로 확인). VPN 연결은 켜져 있는 시간만큼 과금되므로 destroy로 꼭 지우고, 고객사 leftovers 결과(VPN 연결·가상 프라이빗 게이트웨이·고객 게이트웨이 없음)를 계정 주인에게 알린다.
  - 당일 VPN 쪽 문제로 apply가 막히면 `enable_vpn = false`로 한다. `30_verify`가 VPN 터널, ERP 어댑터 → 시연 ERP, 시연 EC2 → 내부 ALB를 SKIP(이유 표시)하고 시연 EC2 안에서 ERP 2종 응답만 본다. 그때 VPN 경로는 1/12 교육용 계정 첫날 확인한다([runbook.md](runbook.md) 3).
- 같은 날 지우고 다시 만들 수 있게 아래 값을 쓴다(`envs/precheck.tfvars.example`). `20_apply`·`90_destroy`가 이 값이 정확히 들어 있는지 보고, 없으면 멈춘다(복구 기간은 apply 때 state에 들어간 값으로 지우므로 apply 전에 본다). `90_destroy`는 destroy 뒤 `venfit-customer-a/`로 시작하는 삭제 대기 비밀 값을 바로 지운다.

  | 변수 | 사전 점검 | 본 배포(교육용) | 이유 |
  |---|---|---|---|
  | `secret_recovery_window_days` | 0 | 0 | 지운 비밀 값 이름을 바로 다시 쓴다 |
  | `force_destroy_data` | true | false(1/23 삭제 직전에 true) | S3 객체·ECR 이미지·Backup 복구 지점이 남아도 destroy |
  | `db_deletion_protection` | false | true(1/23 삭제 직전에 false) | Aurora 클러스터를 지울 수 있게 |
  | `db_skip_final_snapshot` | true | false | 마지막 스냅샷이 남으면 요금과 이름 충돌 |
  | `enable_backup_vault_lock` | false | true(`backup_vault_lock_mode = "governance"`) | 잠금이 있으면 보관 기간(7일) 안에는 복구 지점을 못 지운다. compliance 모드는 1/23에 보관소를 못 지워 쓰지 않는다 |
  | `enable_guardduty` | false | true(계정 허용 시) | |
  | `budget_limit_usd` | 10 | 270 | |

계정 이식성: 계정 ID·역할 ARN·버킷 이름은 코드에 적지 않는다. 버킷 이름에는 계정 ID를 붙인다(`data.aws_caller_identity`). state 버킷도 계정마다 bootstrap이 만들고, 잠금은 S3 잠금 파일(`use_lockfile`)이라 DynamoDB 잠금 테이블이 없다. 계정마다 `backend.<환경>.hcl`을 따로 둔다(예시만 커밋).

## 점검 표

| 순서 | 확인 내용 | 통과 기준 |
|---|---|---|
| 1 | 빈 계정에서 `plan` → `apply`, 바로 다시 `plan` | 오류 없음, 걸린 시간 기록, 두 번째 plan은 변경 0 |
| 2 | EKS 1.35·AL2023 노드 6대, 애드온 | 영역마다 2대, Spot 확보, 애드온 모두 정상 |
| 3 | IRSA | External Secrets가 비밀 값을 가져오고, 에이전트가 Haiku를 호출하고, 허용 안 한 모델은 거부됨 |
| 4 | 네트워크 | VPN 터널 2개 UP, 시연 EC2 → 내부 ALB, ERP 어댑터 → 시연 ERP, SSM 포트 포워딩, 네트워크 정책 차단(들어오는·나가는 방향, 시험 네임스페이스 `precheck-netpol`). VPN을 못 켜면(`enable_vpn = false`) 앞의 셋은 SKIP, 대신 시연 EC2 안에서 ERP 2종 응답 |
| 5 | 배포 경로 | Jenkins가 뜨고, 시험 작업이 IRSA로 ECR에 이미지를 푸시하고, BuildKit rootless가 특권·AWS 권한 없이 빌드하고(푸시는 하지 않음), Argo CD가 그 이미지로 테스트 앱 배포 |
| 6 | 운영 | 스케줄(노드 0↔6, Aurora 클러스터·시연 EC2 중지·시작) 수동 실행, CloudTrail 기록, 예산 알림 |
| 7 | 중앙 연결(**12/22에 하지 않음**, 1/12 주 첫날 교육용 계정에서) | 고객사 파드 → 중앙 배포 API: manifest 받기, KMS 공개 키로 서명 확인, 신호 1건 202 |
| 8 | 정리 | `terraform destroy` 후 콘솔에 NAT·EIP·EBS·로드 밸런서·VPN·Aurora 클러스터·스냅샷·로그 그룹이 남지 않음 |

## 권한 목록 뽑기

점검이 끝나면 IAM Access Analyzer의 정책 생성 기능으로 CloudTrail 기록에서 실제로 쓴 권한을 뽑는다.

- **추적과 Access Analyzer 역할은 `10_bootstrap.sh`가 맨 먼저 만든다**(bootstrap `create_precheck_trail = true`, 사전 점검만). 추적 `venfit-customer-a-precheck-trail`(모든 리전·글로벌 서비스 관리 이벤트, S3 `venfit-customer-a-precheck-trail-<계정 ID>`), 역할 `service-role/AccessAnalyzerMonitorServiceRole_venfit-customer-a`. 그래서 state 버킷·본체 apply 전 작업까지 기록된다.
- 역할 권한은 IAM 사용 설명서 예시와 같다: 신뢰 주체 `access-analyzer.amazonaws.com`, `cloudtrail:GetTrail`, `iam:GenerateServiceLastAccessedDetails`, `iam:GetServiceLastAccessedDetails`, 추적 버킷 `s3:GetObject`·`s3:ListBucket`.
- `80_permissions.sh`는 값을 따로 받지 않는다. 추적·역할은 bootstrap 출력, 시작 시각은 `apply-times.md` 첫 줄(추적을 만든 시각), 주체는 지금 자격 증명.
- **destroy 뒤 `99_leftovers.sh`가 지운다**(bootstrap을 `create_precheck_trail = false`로 다시 apply, 추적 버킷은 로그와 함께 지움). 그래서 권한 목록은 반드시 그 전(12:10)에 뽑는다.
- 본체 트레일(`venfit-customer-a-trail`)은 본체 apply 뒤에 생겨 그 전 작업이 빠지므로 사전 점검에서는 쓰지 않는다. 교육용 계정(`ENV=edu`)은 본체 트레일과 `ACCESS_ANALYZER_ROLE`(직접 준비한 역할)을 쓴다.
- 두 레포는 **같은 IAM 사용자**로 돌린다. 고객사를 다 지운 뒤에 중앙을 시작하므로 시간이 겹치지 않고, 초안에는 이 레포의 동작만 남는다. 고객사 leftovers가 끝나기 전에 중앙을 시작하지 않는다.
- 비용: 고객사가 떠 있는 동안 같은 계정에 추적이 두 개(고객사 본체, 고객사 사전 점검)라 두 번째는 관리 이벤트가 유료다(10만 건당 요금, 당일 요금 페이지 확인). 하루 사용량이라 1~2 USD 안쪽으로 본다.
- 한계: `iam:PassRole`과 S3 객체 단위 동작(데이터 이벤트)은 결과에 나오지 않는다. 손으로 더한다.
- 결과는 [required-permissions.md](required-permissions.md)에 정리한다.

## 당일 순서 (12/22 화)

사람이 할 일은 ① 자격 증명 연결, ② tfvars 몇 칸 채우기, ③ 아래 명령을 순서대로 실행하기뿐이다.
모든 스크립트는 시작할 때 `AWS_PROFILE`과 계정 ID를 보여 주고 "이 계정이 맞습니까?"를 묻는다. `DRY_RUN=1`이면 실행할 명령만 출력한다.

| 시각 | 명령 | 하는 일 | 점검 표 |
|---|---|---|---|
| 전날까지 | 아래 "미리 할 일" | 한도·모델 사용 신청, CLI 설치, 프로필 등록 | |
| 09:00 | `make precheck-preflight` | 자격 증명, 리전, vCPU·EIP·VPC 한도, a·b·c t3.large, Bedrock 프로필, CLI 버전(조회만) | |
| 09:15 | `make precheck-bootstrap` | **사전 점검 추적·Access Analyzer 역할 먼저**, 그다음 state 버킷, `backend.precheck.hcl` | |
| 09:30 | `make precheck-apply` | 1차(클러스터) → 2차(애드온) → 다시 plan(변경 0). 약 1시간 15분(Aurora 3개를 차례로 만든다). 시각은 `precheck-results/precheck/apply-times.md`, plan은 `plan-1-cluster.json`·`plan-2-addons.json`(InfraFit 입력, 커밋·공유 금지) | 1 |
| 10:50 | `make precheck-verify` | 노드·애드온, IRSA·Bedrock, VPN·ALB·ERP·네트워크 정책, Aurora writer·reader·영역, ES 3노드·Kibana, Valkey, ECR 푸시·Argo CD, CloudTrail·예산, 스케줄 수동(30분 넘게) | 2~6 |
| 12:10 | `make precheck-permissions` | bootstrap이 만든 사전 점검 추적·역할로 실제 쓴 권한 뽑기(입력 값 없음, 추적을 지우기 전에) | |
| 12:25 | `make precheck-destroy` → `make precheck-leftovers` | ES·로드 밸런서·볼륨 먼저, `terraform destroy`(40~50분). leftovers가 사전 점검 추적·역할도 지운다. 남은 유료 자원 찾기 | 8 |
| 13:15 | 계정 주인에게 leftovers 결과 알리기 | VPN 연결·가상 프라이빗 게이트웨이·고객 게이트웨이가 남지 않았다(계정 주인 요청) | |
| 13:30 | (venfit-infra-central) `make precheck-preflight` → `bootstrap` → `apply` → `verify` → `permissions` → `destroy` → `leftovers` | 고객사를 **다 지운 뒤** 같은 계정에 중앙을 만들고 확인하고 지운다. 중앙 `docs/precheck.md` | |
| 15:30 | 두 레포 state 버킷 | leftovers가 알려 준 명령으로 사람이 지운다 | |

두 시스템은 동시에 뜨지 않는다. 그래서 같은 IAM 사용자로 돌려도 권한 초안이 섞이지 않고, 오전에 FAIL이 나도 오후에 여유가 있다.
연결 시험(`make precheck-link`, 점검 표 7)은 12/22에 하지 않는다. 실제 구성(중앙 운영 계정 ↔ 고객사 교육용 계정)에서 1/12 주 첫날 한다([runbook.md](runbook.md) 3).

장애 전환(`make precheck-failover`)은 12/22에 하지 않는다. 1/12~1/16 교육용 계정에서 `ENV=edu`로 한다([runbook.md](runbook.md) 5).

### 연결 시험(`50_link.sh`, 1/12 주 첫날)

교육용 계정(`ENV=edu`)에서 venfit-deploy `root.yaml`을 적용하기 **전**에 돌린다(그 뒤에는 NetworkPolicy가 시험 파드의 바깥 통신을 막는다). 두 레포는 서로의 코드·state를 참조하지 않는다. 중앙 값은 **실행할 때** 입력한다.

| 입력(환경 변수) | 값 | 어디서 |
|---|---|---|
| `CENTRAL_API_URL` | 중앙 배포 API 주소(https) | 중앙 `terraform output -raw distribution_api_url` |
| `CENTRAL_CUSTOMER_ID` | 고객사 ID | 중앙 운영 계정 30_verify(`ENV=prod`)가 등록한 시험 고객사(`precheck-customer-a`) |
| `CENTRAL_CUSTOMER_KEY` | 고객사 키 | 중앙 30_verify가 만든 시험 키. 비우면 화면에 보이지 않게 묻는다 |
| `CENTRAL_PUBLIC_KEY_PEM` | 서명 공개 키 PEM 파일 경로 | 중앙 30_verify가 만든 `bundle-signing.pem` |
| `LINK_ENV` (선택) | 위 네 값을 담은 파일 | 중앙 `precheck-results/prod/link.env`(`KEY=값` 줄만 읽는다, 실행하지 않는다) |

1. 네 값을 비밀 값 `venfit-customer-a/central`에 넣고(`api_url`, `customer_id`, `customer_key`, `public_key_pem`), ExternalSecret `precheck-central`을 바로 동기화한다.
2. `venfit-app`에 파드 `precheck-link`(python 3.13.18-alpine, root 아님, 읽기 전용, 표준 라이브러리만)를 띄운다. 코드는 `precheck/link/link_test.py`를 ConfigMap으로 넣는다.
3. 파드가 확인하는 것: 키 없이 부르면 401 → 고객사 키로 `GET /manifest` → S3 서명 URL로 `manifest.json` 받기 → 공개 키로 ECDSA P-256 서명 확인(payload 한 바이트를 바꾸면 실패해야 통과) → 금지 필드(`unit_price`)가 섞인 신호는 400 → 다섯 필드 신호 1건 202.
4. 결과는 `precheck-results/precheck/link.md`, 파드 출력은 `link.txt`. 끝나면 파드와 ConfigMap을 지운다.

- 시험이 끝나면 비밀 값 `venfit-customer-a/central`에는 시험 고객사 값이 남는다. runbook 4에서 실제 값으로 바꾼다.
- NetworkPolicy를 적용한 뒤에는 `venfit-app` 동기화 파드의 바깥 HTTPS 허용을 같은 방식으로 확인한다.
- 검증기는 CI에서 openssl로 만든 서명으로 시험한다(`precheck` 작업).

명령 앞에 `AWS_PROFILE=<프로필>`을 붙인다(예: `AWS_PROFILE=precheck make precheck-apply`). 1/12 교육용 계정도 같은 명령에 `ENV=edu`를 붙여 쓴다(9 "정리"는 1/23).
결과 표는 `precheck-results/precheck/*.md`에 남는다(계정 ID가 들어가므로 커밋하지 않는다).

## 사람이 채울 값

| 파일 | 칸 | 값을 구하는 곳 |
|---|---|---|
| `envs/precheck.tfvars` (`envs/precheck.tfvars.example` 복사) | `aws_profile` | `aws configure --profile precheck`로 만든 개인 계정 IAM 사용자 프로필 이름 |
| | `budget_emails` | 예산 알림을 받을 메일 |
| | `eks_public_endpoint_cidrs` | 내 공인 IP(`https://checkip.amazonaws.com`) + `/32` |
| 환경 변수 | `AWS_PROFILE` | 위 프로필 이름 |
| 환경 변수(권한 목록, 교육용 계정만) | `ACCESS_ANALYZER_ROLE` | 사전 점검은 비운다(bootstrap이 만든다). 교육용 계정은 직접 준비한 서비스 역할 ARN |
| `backend.precheck.hcl` | (자동) | `10_bootstrap.sh`가 만든다 |

## 미리 할 일 (12/21까지)

- 개인 계정에 IAM 사용자(관리자 권한)와 액세스 키를 만들고 프로필로 등록한다. 루트 키는 쓰지 않는다.
- Service Quotas: 온디맨드 Standard vCPU 16 이상, Spot Standard vCPU 12 이상, EIP 5(기본) 확인. 모자라면 증가 신청(하루 넘게 걸릴 수 있다).
- Bedrock 콘솔 → Model access에서 Claude Haiku 5.5 사용 신청(Anthropic 모델은 사용 목적 양식이 필요할 수 있다).
- 노트북에 terraform 1.10 이상, kubectl, helm, AWS CLI v2, Session Manager 플러그인, python3, make를 설치한다.
- 이 레포를 main 최신으로 받는다(Argo CD 시험 앱은 main의 `precheck/manifests/argocd-app`을 읽는다).

## FAIL이 나면

| 항목 | 먼저 볼 곳 |
|---|---|
| preflight 한도 | Service Quotas 증가 신청. 영역 문제면 `azs`에서 그 영역을 d로 |
| apply 오류 | 오류 메시지의 자원. 권한 오류면 `docs/required-permissions.md`에 적는다. 같은 이름 충돌이면 `99_leftovers.sh`로 남은 것을 찾는다 |
| 두 번째 plan 변경 | `precheck-results/precheck/second-plan.txt`. 바뀌는 속성을 코드에 맞추거나 `ignore_changes` |
| 노드 수·영역 분포 | `kubectl get nodes -L topology.kubernetes.io/zone`, ASG 활동 기록(Spot 부족이면 영역 하나에 몰린다) |
| 노드 AMI | 노드 그룹 `ami_type`(AL2023) |
| EKS 애드온·배포 | `kubectl -n <ns> describe deploy <이름>`, `kubectl get events -A --sort-by=.lastTimestamp` |
| Jenkins 컨트롤러 | `kubectl -n cicd describe pod jenkins-0`(볼륨 영역, PriorityClass) |
| External Secrets | `kubectl -n venfit-app describe externalsecret precheck-central`(secret-reader 역할 주석, 비밀 값 이름) |
| Bedrock 호출 | `precheck-results/precheck/bedrock.log`. AccessDenied면 모델 사용 신청 또는 IAM(bedrock.tf "확인 필요") |
| 허용 안 한 모델 거부 | 같은 로그. 거부되지 않으면 에이전트 정책에 넓은 허용이 섞였다 |
| VPN 터널 | 시연 EC2 `/var/log/venfit-demo-onprem.log`(SSM 셸), `sudo ipsec statusall` |
| ERP 어댑터 → 시연 ERP | VPN 터널, 시연 EC2 보안 그룹, `docker ps`(ERP 빌드에 10분쯤) |
| 네트워크 정책 | `precheck-results/precheck/netpol.log`. 허용 파드도 못 닿으면 서버 파드(`kubectl -n precheck-netpol describe pod netpol-server`). 막혀야 할 파드가 닿으면 VPC CNI 애드온 설정 `enableNetworkPolicy`(eks.tf)와 `kubectl -n kube-system get ds aws-node`의 네트워크 정책 에이전트 컨테이너 |
| ECR 푸시 | `kubectl -n cicd logs precheck-ecr-push -c login`(IRSA), `-c push`(저장소 이름, 태그 중복) |
| BuildKit 빌드 | `precheck-results/precheck/build.log`, `kubectl -n cicd describe pod precheck-build`. `newuidmap`·`user namespace` 오류면 노드의 사용자 이름공간 설정, `read-only file system`이면 `build.yaml`과 `eks_addons.tf` 빌드 컨테이너의 `readOnlyRootFilesystem`을 false로 바꿔 다시 본다(Trivy KSV-0014 예외를 이유와 함께 `.trivyignore`에) |
| Argo CD 테스트 앱 | `kubectl -n argocd describe application precheck-app`(main에 `precheck/manifests/argocd-app`이 있는지) |
| 내부 ALB | `kubectl -n kube-system logs deploy/aws-load-balancer-controller`(서브넷 태그, IRSA) |
| 시연 EC2 → 내부 ALB | VPN 경로 전파, ALB 보안 그룹이 `onprem_cidr`을 받는지 |
| CloudTrail | 15분쯤 늦게 보인다. 다시 돌린다 |
| 스케줄 수동 실행 | ASG 활동 기록, RDS 이벤트(Aurora 클러스터 시작은 인스턴스 3개가 다 켜질 때까지 10분 남짓) |
| Aurora writer·reader 접속 | `kubectl -n venfit-app logs precheck-db-reach`, DB 보안 그룹(노드 보안 그룹에서 5432), `aws rds describe-db-clusters` 상태 |
| Elasticsearch 3노드 | `kubectl -n observability describe elasticsearch precheck-es`, 파드 Pending이면 노드 메모리(2Gi × 3)·gp3 볼륨 영역, `kubectl -n elastic-system logs sts/eck-operator`. `ImagePullBackOff`(not found)면 그 버전 이미지가 레지스트리에 없다(12/19의 9.6.1). preflight 7번이 미리 본다 |
| VPN 너머 시험(ERP, 시연 EC2 → ALB) | verify가 시연 EC2에서 모은 `precheck-results/<환경>/demo-onprem-diag.log`를 본다: `ipsec statusall`(터널 1 ESTABLISHED·INSTALLED), `ip xfrm policy`(10.40 ↔ 10.30), `docker ps`(ERP 컨테이너), 부팅 로그. VPN 터널은 1개 UP이 정상(터널 2 대기) |
| Kibana | `kubectl -n observability describe kibana precheck-kb`, ES가 green인지 먼저 본다 |
| apply 2-addons `mservice.elbv2.k8s.aws` 웹훅 오류 | ALB 컨트롤러가 준비되기 전에 다른 차트가 Service를 만들었다(PR #103에서 순서를 걸었다). `make precheck-apply`를 다시 돌리면 애드온이 있을 때 1-cluster를 건너뛰고 2-addons만 한다 |
| Valkey | `kubectl -n venfit-agent logs precheck-valkey-check`, `describe pod precheck-valkey`(Docker Hub 이미지 받기, NAT) |
| 남은 자원 | `99_leftovers.sh`가 사전 점검 추적·역할을 지운 뒤 남은 것을 찾는다. 출력한 명령은 사람이 확인하고 실행. state 버킷은 마지막에 |

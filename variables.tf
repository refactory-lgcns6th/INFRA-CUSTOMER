variable "project" {
  type    = string
  default = "venfit"
}

variable "customer" {
  description = "설치하는 고객사 이름 (자원 이름에 붙음)"
  type        = string
  default     = "customer-a"
}

variable "region" {
  type    = string
  default = "ap-northeast-2"
}

variable "aws_profile" {
  description = "로컬 apply용 AWS 프로필 이름. CI에서는 빈 값"
  type        = string
  default     = ""
}

# ---------- 네트워크 ----------
variable "vpc_cidr" {
  type    = string
  default = "10.30.0.0/16"
}

variable "azs" {
  description = "가용 영역 3곳(아키텍처 v2.4). 영역마다 퍼블릭·프라이빗·DB 서브넷 하나씩, 모두 9개. 어느 영역에서 t3.large를 못 띄우면 그 영역을 d로 바꾼다"
  type        = list(string)
  default     = ["ap-northeast-2a", "ap-northeast-2b", "ap-northeast-2c"]
}

variable "nat_per_az" {
  description = "NAT 게이트웨이를 영역마다 1개(3개) 둔다. false면 a에 1개만(사전 점검·비용 절감용). 바꾸면 프라이빗 라우팅이 바뀐다"
  type        = bool
  default     = true
}

# ---------- Site-to-Site VPN / 시연용 온프레미스 ----------
variable "enable_vpn" {
  description = "고객사 온프레미스(ERP·SSO)와 Site-to-Site VPN으로 연결"
  type        = bool
  default     = true
}

variable "enable_demo_onprem" {
  description = "같은 계정에 시연용 온프레미스 VPC와 EC2(strongSwan, ERP 2종, Keycloak, 메일 서버)를 만든다"
  type        = bool
  default     = true
}

variable "onprem_cidr" {
  description = "온프레미스(또는 시연용 VPC) 대역. 고객사 VPC(vpc_cidr)와 겹치면 안 된다"
  type        = string
  default     = "10.40.0.0/16"
}

variable "customer_gateway_ip" {
  description = "실제 고객사 VPN 장비의 공인 IP. 시연이면 비워 두고 시연 EC2의 EIP를 쓴다"
  type        = string
  default     = ""
}

variable "demo_instance_type" {
  description = "시연 EC2 크기. VPN 장비 + ERP 2종(도담·VDF) + Keycloak + 메일 서버를 함께 돌린다 (아키텍처 v2.2: t3.large)"
  type        = string
  default     = "t3.large"
}

variable "demo_erp_images" {
  description = "가상 고객사 ERP 이미지(키: dodam, vdf). 비우면 venfit-mock-erp/mock_companies에서 그 회사 서비스를 빌드한다. 이미지는 demo_erp_ports의 포트로 API를 연다고 본다"
  type        = map(string)
  default     = { dodam = "", vdf = "" }

  validation {
    condition     = length(setsubtract(keys(var.demo_erp_images), ["dodam", "vdf"])) == 0
    error_message = "demo_erp_images 키는 dodam, vdf만 쓴다."
  }
}

variable "demo_erp_ports" {
  description = "벤핏 VPC에서 열 ERP API 포트 (venfit-mock-erp 기준: 도담 8201 /erp, VDF 8101 /api). 직원용 화면(8200, 8100)은 열지 않고 SSM 포트 포워딩으로 본다"
  type        = map(number)
  default     = { dodam = 8201, vdf = 8101 }
}

variable "demo_erp_repo_url" {
  description = "시연 ERP 코드 저장소 (venfit-mock-erp, 공개). EC2가 첫 부팅 때 받는다"
  type        = string
  default     = "https://github.com/refactory-lgcns6th/venfit-mock-erp.git"
}

variable "demo_erp_git_ref" {
  description = "시연 ERP 커밋(또는 태그). 바꾸면 시연 EC2를 새로 만든다. 기본은 2026-12-15 develop 병합 커밋"
  type        = string
  default     = "4c837412f7111b4b2baf832c7b11710a8374a1b5"
}

variable "demo_erp_seed_data" {
  description = "시연 ERP를 시연 데이터(PR-1042 등)와 함께 시작한다 (MOCK_ERP_DEMO=1, 볼륨이 비어 있을 때만)"
  type        = bool
  default     = true
}

variable "keycloak_image" {
  description = "시연용 Keycloak 이미지 (quay.io에서 확인한 태그)"
  type        = string
  default     = "quay.io/keycloak/keycloak:26.8.2"
}

variable "mail_server_image" {
  description = "시연 메일 서버(회사 메일 역할) 이미지. Mailpit: SMTP와 조회 API(웹 화면과 같은 포트)"
  type        = string
  default     = "axllent/mailpit:v1.35.1"
}

variable "keycloak_port" {
  description = "시연 Keycloak HTTP 포트"
  type        = number
  default     = 8080
}

# ---------- EKS ----------
variable "eks_version" {
  description = "표준 지원 중인 버전만 쓴다. 확장 지원 버전은 클러스터 요금이 6배(시간당 0.60 USD). 1.35 표준 지원 종료 2027-03-27"
  type        = string
  default     = "1.35"
}

variable "eks_public_endpoint_cidrs" {
  description = "kubectl로 접속할 수 있는 IP 대역. 시연 기간에는 팀 IP만 넣는다"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "node_instance_types" {
  description = "Spot 확보를 위해 같은 크기 두 종류를 둔다"
  type        = list(string)
  default     = ["t3.large", "t3a.large"]
}

variable "node_capacity_type" {
  description = "SPOT 또는 ON_DEMAND. 1/12~1/15는 SPOT, 1/15(금) 18:00 노드가 0대가 된 뒤 ON_DEMAND로 바꿔 apply(1/16~1/22). 바꾸면 노드 그룹이 교체된다"
  type        = string
  default     = "SPOT"

  validation {
    condition     = contains(["SPOT", "ON_DEMAND"], var.node_capacity_type)
    error_message = "SPOT 또는 ON_DEMAND만 쓸 수 있다."
  }
}

variable "node_min" {
  description = "밤·주말에 0대까지 내리므로 0"
  type        = number
  default     = 0
}

variable "node_desired" {
  description = "근무시간 노드 수. 가용 영역 a·b·c에 2대씩 나뉜다. 영역 하나가 멈춰도 남은 4대가 전부를 받는다"
  type        = number
  default     = 6
}

variable "node_max" {
  description = "노드 그룹 최대 수. node_desired보다 작으면 안 된다"
  type        = number
  default     = 6
}

variable "enable_work_hours_schedule" {
  description = "평일 근무시간에만 노드·Aurora·시연 EC2를 켠다(Asia/Seoul)"
  type        = bool
  default     = true
}

variable "install_k8s_addons" {
  description = "클러스터를 먼저 만들고, 두 번째 apply에서 true로 바꿔 ALB 컨트롤러·External Secrets를 설치"
  type        = bool
  default     = false
}

# ---------- LLM ----------
variable "bedrock_inference_mode" {
  description = "global: Global 교차 리전 추론 프로필(global.<ID>)로 부른다(요청이 해외 리전에서 처리될 수 있음). regional: 서울 리전 안에서만 처리한다(국내 처리가 필요한 고객사, 기능명세서 SYS-12). regional이면 서울 리전 안 호출을 지원하는 모델만 넣는다(README)"
  type        = string
  default     = "global"

  validation {
    condition     = contains(["global", "regional"], var.bedrock_inference_mode)
    error_message = "global 또는 regional만 쓸 수 있다."
  }
}

variable "bedrock_model_ids" {
  description = "에이전트가 부를 모델. 기본은 Haiku 5.5만. 상위 모델(예: anthropic.claude-sonnet-5-5)은 여기에 더한다(호출 비율 상한은 앱 설정)"
  type        = list(string)
  default     = ["anthropic.claude-haiku-5-5"]
}

variable "bedrock_fallback_model_ids" {
  description = "장애 때 쓸 대체 모델. 미리 검증한 모델만 넣는다(기능명세서 SYS-10). 허용 목록에 합쳐진다"
  type        = list(string)
  default     = []
}

variable "enable_bedrock_app_profiles" {
  description = "모델마다 애플리케이션 추론 프로필을 만들어 Component·Model 태그로 비용을 따로 본다"
  type        = bool
  default     = true
}

# ---------- DB ----------
variable "db_reader_count" {
  description = "Aurora reader 수. 2면 writer(a)·reader(b)·reader(c) 3개 영역. 0이면 writer 하나(비용 절감용)"
  type        = number
  default     = 2
  validation {
    condition     = var.db_reader_count >= 0 && var.db_reader_count <= 2
    error_message = "db_reader_count는 0~2(영역 a·b·c에 하나씩)."
  }
}

variable "db_instance_class" {
  description = "Aurora 인스턴스 크기. db.t4g.medium은 Aurora PostgreSQL에서 가장 작은 크기"
  type        = string
  default     = "db.t4g.medium"
}

variable "db_engine_version" {
  description = "Aurora PostgreSQL 버전(부 버전까지). 2026-12-19 서울에서 db.t4g.medium으로 고를 수 있는 16의 최신"
  type        = string
  default     = "16.16"
}

variable "db_deletion_protection" {
  description = "Aurora 클러스터 삭제 보호. 지우기 전(사전 점검, 1/23)에 false로 apply 한다"
  type        = bool
  default     = true
}

variable "db_skip_final_snapshot" {
  description = "destroy 때 마지막 스냅샷을 남기지 않는다. 사전 점검만 true"
  type        = bool
  default     = false
}

# ---------- 어느 계정에서나 만들고 지우기 (사전 점검, 1/23 삭제) ----------
variable "secret_recovery_window_days" {
  description = "Secrets Manager 비밀 값 삭제 대기 기간(일). 0이면 바로 지워 같은 이름으로 다시 만들 수 있다(작업 지시 v6). 7~30으로 늘리면 실수로 지운 값을 되살릴 수 있다"
  type        = number
  default     = 0

  validation {
    condition     = var.secret_recovery_window_days == 0 || (var.secret_recovery_window_days >= 7 && var.secret_recovery_window_days <= 30)
    error_message = "0 또는 7~30만 쓸 수 있다."
  }
}

variable "force_destroy_data" {
  description = "destroy 때 S3 객체·ECR 이미지·Backup 복구 지점이 남아 있어도 지운다. 사전 점검과 1/23 삭제 직전에만 true"
  type        = bool
  default     = false
}

# ---------- 비용 ----------
variable "budget_limit_usd" {
  description = "월 예산(USD). 실제 80%, 예측 100%에서 메일 알림. 근거: 사용 신청서 v17 264.44 USD(1/12~1/22). 사전 점검 계정은 10"
  type        = number
  default     = 270
}

variable "budget_emails" {
  type    = list(string)
  default = []
}

variable "audit_retention_days" {
  description = "감사 로그 S3 버킷 보관 기간(일). 요구사항 NFR-RET-001·ISO-001 가정값 1년"
  type        = number
  default     = 365
}

variable "es_snapshot_retention_days" {
  description = "Elasticsearch 스냅샷 버킷에서 객체를 지우는 기간(일). 스냅샷 정책(SLM) 보관 기간과 같게 둔다"
  type        = number
  default     = 30
}

variable "log_retention_days" {
  description = "CloudWatch 로그 그룹 보관 기간(일): VPC 흐름 로그, EKS 제어부, CloudTrail 사본. 운영 로그 30일(NFR-RET-001 가정값)"
  type        = number
  default     = 30
}

# ---------- 보안 · 복구 (security.tf) ----------
# IAM 역할을 만들 수 없는 계정이면 해당 항목을 끈다(CloudTrail, 흐름 로그, Backup은 서비스 역할이 필요하다)
variable "enable_cloudtrail" {
  description = "다중 리전 CloudTrail(관리 이벤트) -> S3 + CloudWatch Logs. 계정에 조직 트레일이 이미 있으면 중복 비용을 확인한다"
  type        = bool
  default     = true
}

variable "cloudtrail_s3_retention_days" {
  description = "CloudTrail 로그를 S3에 남기는 기간(일)"
  type        = number
  default     = 365
}

variable "enable_guardduty" {
  description = "GuardDuty 탐지기. 계정에 이미 있거나(조직 관리) 권한이 없으면 false"
  type        = bool
  default     = true
}

variable "enable_backup" {
  description = "AWS Backup으로 RDS 스냅샷(평일 12:00 KST) + 보관소 잠금(거버넌스 모드)"
  type        = bool
  default     = true
}

variable "enable_backup_vault_lock" {
  description = "Backup 보관소 잠금. 모드는 backup_vault_lock_mode. 같은 날 지울 사전 점검 계정은 false"
  type        = bool
  default     = true
}

variable "backup_vault_lock_mode" {
  description = "보관소 잠금 모드. governance(기본, 권한 있는 사용자가 잠금을 풀 수 있음) | compliance(유예 기간 뒤 되돌릴 수 없음, 복구 지점이 있으면 보관소를 지울 수 없음)"
  type        = string
  default     = "governance"
  validation {
    condition     = contains(["governance", "compliance"], var.backup_vault_lock_mode)
    error_message = "backup_vault_lock_mode는 governance 또는 compliance."
  }
}

variable "backup_vault_lock_changeable_days" {
  description = "compliance 모드의 유예 기간(일, 3 이상). 이 기간 안에만 잠금을 바꾸거나 풀 수 있다. governance에서는 쓰지 않는다"
  type        = number
  default     = 3
  validation {
    condition     = var.backup_vault_lock_changeable_days >= 3
    error_message = "유예 기간은 3일 이상이어야 한다(AWS Backup 제한)."
  }
}

variable "backup_retention_days" {
  description = "AWS Backup 복구 지점 보관 기간(일). 보관소 잠금의 최소 보관 기간과 같다"
  type        = number
  default     = 7
}

variable "enable_flow_logs" {
  description = "VPC 흐름 로그 -> CloudWatch Logs (보관 log_retention_days)"
  type        = bool
  default     = true
}

# ---------- 알림 (alerts.tf, eks_addons.tf Argo CD) ----------
variable "aws_alert_slack_webhook_url" {
  description = "GuardDuty 탐지·백업 실패를 보낼 Slack 수신 웹훅 주소(https://hooks.slack.com/...). envs/<환경>.tfvars에만 넣는다(커밋 금지). 비우면 AWS 이벤트 알림을 만들지 않는다"
  type        = string
  default     = ""
  sensitive   = true
  validation {
    condition     = var.aws_alert_slack_webhook_url == "" || startswith(var.aws_alert_slack_webhook_url, "https://")
    error_message = "https:// 로 시작하는 주소이거나 비워 둔다."
  }
}

variable "guardduty_alert_min_severity" {
  description = "Slack으로 보낼 GuardDuty 탐지의 최소 심각도(GuardDuty 기준 7.0~8.9 높음, 9.0~10.0 심각)"
  type        = number
  default     = 7
}

variable "argocd_slack_channel" {
  description = "Argo CD 배포 알림(배포 완료·동기화 실패·Degraded)을 보낼 Slack 채널 이름. 비우면 구독을 만들지 않는다. 봇 토큰은 비밀 값 <name>/slack-deploy"
  type        = string
  default     = ""
}

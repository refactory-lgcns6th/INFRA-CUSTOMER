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
  type    = list(string)
  default = ["ap-northeast-2a", "ap-northeast-2c"]
}

# ---------- Site-to-Site VPN / 시연용 온프레미스 ----------
variable "enable_vpn" {
  description = "고객사 온프레미스(ERP·SSO)와 Site-to-Site VPN으로 연결"
  type        = bool
  default     = true
}

variable "enable_demo_onprem" {
  description = "같은 계정에 시연용 온프레미스 VPC와 EC2(strongSwan, 시연 ERP, Keycloak)를 만든다"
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

variable "demo_erp_image" {
  description = "시연용 ERP 컨테이너 이미지. 비우면 ERP 컨테이너를 띄우지 않는다"
  type        = string
  default     = ""
}

variable "demo_erp_port" {
  description = "시연용 ERP API 포트 (test-repo ERP 프로토타입 기본값)"
  type        = number
  default     = 8765
}

variable "keycloak_image" {
  description = "시연용 Keycloak 이미지 (quay.io에서 확인한 태그)"
  type        = string
  default     = "quay.io/keycloak/keycloak:26.8.2"
}

variable "keycloak_port" {
  type    = number
  default = 8080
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
  description = "SPOT 또는 ON_DEMAND. 시연 주간(1/19~1/22)에만 ON_DEMAND. 바꾸면 노드 그룹이 교체된다"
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
  description = "근무시간 노드 수. 두 AZ(a·c)에 2대·1대로 나뉜다"
  type        = number
  default     = 3
}

variable "node_max" {
  type    = number
  default = 4
}

variable "enable_work_hours_schedule" {
  description = "평일 근무시간에만 노드·RDS·시연 EC2를 켠다(Asia/Seoul)"
  type        = bool
  default     = true
}

variable "install_k8s_addons" {
  description = "클러스터를 먼저 만들고, 두 번째 apply에서 true로 바꿔 ALB 컨트롤러·External Secrets를 설치"
  type        = bool
  default     = false
}

# ---------- LLM ----------
variable "bedrock_model_ids" {
  description = "에이전트가 부를 수 있는 Bedrock 기본 모델 ID. 서울은 Global 추론 프로필(global.<ID>)로만 부른다"
  type        = list(string)
  default     = ["anthropic.claude-haiku-5-5"]
}

# ---------- DB ----------
variable "db_instance_class" {
  type    = string
  default = "db.t4g.small"
}

variable "db_allocated_storage" {
  type    = number
  default = 20
}

variable "db_engine_version" {
  type    = string
  default = "16"
}

variable "db_deletion_protection" {
  type    = bool
  default = true
}

# ---------- 메일 ----------
variable "ses_domain" {
  description = "벤핏 메일함 도메인(예: venfit-a.example.com). 비우면 SES 도메인을 만들지 않음"
  type        = string
  default     = ""
}

# ---------- 비용 ----------
variable "budget_limit_usd" {
  description = "월 예산. 실제 80%, 예측 100%에서 메일 알림"
  type        = number
  default     = 200
}

variable "budget_emails" {
  type    = list(string)
  default = []
}

variable "log_retention_days" {
  type    = number
  default = 7
}

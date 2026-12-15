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
  type    = list(string)
  default = ["t3.large"]
}

variable "node_capacity_type" {
  description = "ON_DEMAND 또는 SPOT"
  type        = string
  default     = "ON_DEMAND"
}

variable "node_min" {
  type    = number
  default = 1
}

variable "node_desired" {
  type    = number
  default = 2
}

variable "node_max" {
  type    = number
  default = 3
}

variable "install_k8s_addons" {
  description = "클러스터를 먼저 만들고, 두 번째 apply에서 true로 바꿔 ALB 컨트롤러·External Secrets를 설치"
  type        = bool
  default     = false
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

# ---------- 메일·로그인 ----------
variable "ses_domain" {
  description = "벤핏 메일함 도메인(예: venfit-a.example.com). 비우면 SES 도메인을 만들지 않음"
  type        = string
  default     = ""
}

variable "cognito_callback_urls" {
  type    = list(string)
  default = ["https://localhost/callback"]
}

# ---------- 선택 구성 ----------
variable "enable_redis" {
  type    = bool
  default = false
}

variable "enable_elasticsearch" {
  type    = bool
  default = false
}

# ---------- 비용 ----------
variable "budget_limit_usd" {
  type    = number
  default = 300
}

variable "budget_emails" {
  type    = list(string)
  default = []
}

variable "log_retention_days" {
  type    = number
  default = 30
}

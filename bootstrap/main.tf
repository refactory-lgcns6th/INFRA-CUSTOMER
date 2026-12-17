# 계정마다 맨 처음 한 번, 노트북에서 로컬 state로 실행한다.
#   cd bootstrap && terraform init && terraform apply -var aws_profile=bootcamp
# 만드는 것
#   1) Terraform state 버킷 (S3 잠금 파일 사용, DynamoDB 필요 없음)
#   2) GitHub OIDC 공급자 + 역할 2개: plan(읽기 전용, PR) / apply(main 병합 후, Environment 승인)
# 부캠 IAM 계정에 IAM 역할·OIDC 공급자를 만들 권한이 없으면 create_github_roles = false 로
# state 버킷만 만든다. 그때 CI는 fmt·validate만 쓰고 apply는 노트북에서 한다.
terraform {
  required_version = ">= 1.10.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
  }
}

variable "region" {
  type    = string
  default = "ap-northeast-2"
}

variable "aws_profile" {
  type    = string
  default = ""
}

variable "github_repo" {
  description = "이 계정에 배포할 수 있는 유일한 레포"
  type        = string
  default     = "refactory-lgcns6th/venfit-infra-customer"
}

variable "github_environment" {
  description = "apply를 허용할 GitHub Environment 이름"
  type        = string
  default     = "customer"
}

variable "name" {
  type    = string
  default = "venfit-customer-a"
}

variable "create_github_roles" {
  description = "IAM 권한이 없으면 false (state 버킷만 만듦)"
  type        = bool
  default     = true
}

variable "create_oidc_provider" {
  description = "계정에 GitHub OIDC 공급자가 이미 있으면 false"
  type        = bool
  default     = true
}

provider "aws" {
  region  = var.region
  profile = var.aws_profile != "" ? var.aws_profile : null
  default_tags {
    tags = { Project = "venfit", ManagedBy = "terraform-bootstrap", Repo = var.github_repo }
  }
}

data "aws_caller_identity" "current" {}

# ---------- state 버킷 ----------
resource "aws_s3_bucket" "tfstate" {
  bucket = "${var.name}-tfstate-${data.aws_caller_identity.current.account_id}"
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket                  = aws_s3_bucket.tfstate.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ---------- GitHub OIDC ----------
locals {
  make_oidc = var.create_github_roles && var.create_oidc_provider
  find_oidc = var.create_github_roles && !var.create_oidc_provider
}

resource "aws_iam_openid_connect_provider" "github" {
  count           = local.make_oidc ? 1 : 0
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"]
}

data "aws_iam_openid_connect_provider" "github" {
  count = local.find_oidc ? 1 : 0
  url   = "https://token.actions.githubusercontent.com"
}

locals {
  oidc_arn = local.make_oidc ? aws_iam_openid_connect_provider.github[0].arn : (local.find_oidc ? data.aws_iam_openid_connect_provider.github[0].arn : "")
}

data "aws_iam_policy_document" "plan_trust" {
  count = var.create_github_roles ? 1 : 0
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values = [
        "repo:${var.github_repo}:pull_request",
        "repo:${var.github_repo}:ref:refs/heads/main",
      ]
    }
  }
}

data "aws_iam_policy_document" "apply_trust" {
  count = var.create_github_roles ? 1 : 0
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_repo}:environment:${var.github_environment}"]
    }
  }
}

resource "aws_iam_role" "plan" {
  count                = var.create_github_roles ? 1 : 0
  name                 = "${var.name}-github-plan"
  assume_role_policy   = data.aws_iam_policy_document.plan_trust[0].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "plan_readonly" {
  count      = var.create_github_roles ? 1 : 0
  role       = aws_iam_role.plan[0].name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

data "aws_iam_policy_document" "state_rw" {
  statement {
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.tfstate.arn]
  }
  statement {
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.tfstate.arn}/*"]
  }
}

resource "aws_iam_role_policy" "plan_state" {
  count  = var.create_github_roles ? 1 : 0
  name   = "tfstate"
  role   = aws_iam_role.plan[0].id
  policy = data.aws_iam_policy_document.state_rw.json
}

resource "aws_iam_role" "apply" {
  count                = var.create_github_roles ? 1 : 0
  name                 = "${var.name}-github-apply"
  assume_role_policy   = data.aws_iam_policy_document.apply_trust[0].json
  max_session_duration = 3600
}

# 처음엔 넓게 시작하고, 자원이 정해지면 필요한 서비스만 남기도록 줄인다
resource "aws_iam_role_policy_attachment" "apply_admin" {
  count      = var.create_github_roles ? 1 : 0
  role       = aws_iam_role.apply[0].name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

output "state_bucket" {
  value = aws_s3_bucket.tfstate.bucket
}

output "plan_role_arn" {
  description = "GitHub 변수 AWS_PLAN_ROLE_ARN 에 넣는다"
  value       = try(aws_iam_role.plan[0].arn, "")
}

output "apply_role_arn" {
  description = "GitHub Environment 변수 AWS_APPLY_ROLE_ARN 에 넣는다"
  value       = try(aws_iam_role.apply[0].arn, "")
}

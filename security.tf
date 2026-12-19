# 보안 · 복구 (계정 전체), 클라우드 아키텍처 v2.0
#   - CloudTrail: 계정의 모든 API 호출 기록. S3에 1년 보관(앱 역할 삭제 거부)하고, 탐지 알림용으로 CloudWatch Logs(30일)에도 보낸다
#   - GuardDuty: 위협 탐지 (계정에서 허용될 때)
#   - AWS Backup: Aurora 클러스터 스냅샷. 보관소 잠금으로 보관 기간 안에는 백업을 지울 수 없게 한다
#   - VPC 흐름 로그는 network.tf(VPC 모듈), EKS 감사 로그는 eks.tf
# 교육용 계정에서 IAM 역할·탐지기를 만들 수 없으면 항목별 enable_* 변수로 끈다.

# ---------- CloudTrail ----------
locals {
  cloudtrail_name = "${local.name}-trail"
}

resource "aws_s3_bucket" "cloudtrail" {
  count  = var.enable_cloudtrail ? 1 : 0
  tags   = { Component = "security" }
  bucket = "${local.name}-cloudtrail-${local.account_id}"
  # 사전 점검·1/23 삭제 때만 true. 1년 보관 중인 감사 로그를 지우므로 본 운영 중에는 false
  force_destroy = var.force_destroy_data
}

resource "aws_s3_bucket_public_access_block" "cloudtrail" {
  count  = var.enable_cloudtrail ? 1 : 0
  bucket = aws_s3_bucket.cloudtrail[0].id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "cloudtrail" {
  count  = var.enable_cloudtrail ? 1 : 0
  bucket = aws_s3_bucket.cloudtrail[0].id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "cloudtrail" {
  count  = var.enable_cloudtrail ? 1 : 0
  bucket = aws_s3_bucket.cloudtrail[0].id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "cloudtrail" {
  count  = var.enable_cloudtrail ? 1 : 0
  bucket = aws_s3_bucket.cloudtrail[0].id
  rule {
    id     = "expire-trail"
    status = "Enabled"
    filter {}
    expiration {
      days = var.cloudtrail_s3_retention_days
    }
  }
}

# CloudTrail이 이 트레일 이름으로만 쓸 수 있게 한다(aws:SourceArn)
data "aws_iam_policy_document" "cloudtrail_bucket" {
  count = var.enable_cloudtrail ? 1 : 0

  statement {
    sid       = "AWSCloudTrailAclCheck"
    actions   = ["s3:GetBucketAcl"]
    resources = [aws_s3_bucket.cloudtrail[0].arn]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = ["arn:aws:cloudtrail:${var.region}:${local.account_id}:trail/${local.cloudtrail_name}"]
    }
  }

  statement {
    sid       = "AWSCloudTrailWrite"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.cloudtrail[0].arn}/AWSLogs/${local.account_id}/*"]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = ["arn:aws:cloudtrail:${var.region}:${local.account_id}:trail/${local.cloudtrail_name}"]
    }
  }

  # 감사·보안 로그 1년 보관 중 앱 역할은 지울 수 없다
  statement {
    sid       = "DenyDeleteByAppRoles"
    effect    = "Deny"
    actions   = local.log_bucket_protected_actions
    resources = [aws_s3_bucket.cloudtrail[0].arn, "${aws_s3_bucket.cloudtrail[0].arn}/*"]
    principals {
      type        = "AWS"
      identifiers = local.app_role_arns
    }
  }

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.cloudtrail[0].arn, "${aws_s3_bucket.cloudtrail[0].arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "cloudtrail" {
  count  = var.enable_cloudtrail ? 1 : 0
  bucket = aws_s3_bucket.cloudtrail[0].id
  policy = data.aws_iam_policy_document.cloudtrail_bucket[0].json
}

resource "aws_cloudwatch_log_group" "cloudtrail" {
  count             = var.enable_cloudtrail ? 1 : 0
  tags              = { Component = "security" }
  name              = "/${local.name}/cloudtrail"
  retention_in_days = var.log_retention_days
}

data "aws_iam_policy_document" "cloudtrail_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "cloudtrail" {
  count              = var.enable_cloudtrail ? 1 : 0
  name               = "${local.name}-cloudtrail"
  assume_role_policy = data.aws_iam_policy_document.cloudtrail_assume.json
}

resource "aws_iam_role_policy" "cloudtrail" {
  count = var.enable_cloudtrail ? 1 : 0
  name  = "write-cloudtrail-log-group"
  role  = aws_iam_role.cloudtrail[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource = "${aws_cloudwatch_log_group.cloudtrail[0].arn}:*"
    }]
  })
}

# 관리 이벤트(쓰기·읽기)만 기록한다. 데이터 이벤트(S3 객체, Lambda 호출)는 유료라 넣지 않는다.
resource "aws_cloudtrail" "this" {
  count = var.enable_cloudtrail ? 1 : 0
  tags  = { Component = "security" }
  name  = local.cloudtrail_name

  s3_bucket_name                = aws_s3_bucket.cloudtrail[0].id
  is_multi_region_trail         = true
  include_global_service_events = true
  enable_log_file_validation    = true

  cloud_watch_logs_group_arn = "${aws_cloudwatch_log_group.cloudtrail[0].arn}:*"
  cloud_watch_logs_role_arn  = aws_iam_role.cloudtrail[0].arn

  depends_on = [aws_s3_bucket_policy.cloudtrail, aws_iam_role_policy.cloudtrail]
}

# ---------- GuardDuty ----------
# 계정에 이미 탐지기가 있거나(조직 관리) 권한이 없으면 enable_guardduty = false.
# 보호 기능(EKS 감사 로그, S3 등)은 계정 기본값을 따른다. 처음 30일은 무료 체험이다.
resource "aws_guardduty_detector" "this" {
  count                        = var.enable_guardduty ? 1 : 0
  tags                         = { Component = "security" }
  enable                       = true
  finding_publishing_frequency = "FIFTEEN_MINUTES"
}

# ---------- AWS Backup: Aurora ----------
resource "aws_backup_vault" "this" {
  count = var.enable_backup ? 1 : 0
  tags  = { Component = "security" }
  name  = "${local.name}-vault"
  # 복구 지점이 남아 있어도 destroy로 지운다(잠금이 없을 때만 된다)
  force_destroy = var.force_destroy_data
}

# 잠금 모드(backup_vault_lock_mode)
#   governance(기본): changeable_for_days 없음. 보관 기간 안에는 일반 사용자가 복구 지점을 지울 수 없지만,
#     권한 있는 사용자는 잠금을 풀 수 있어 1/23에 보관소까지 지울 수 있다.
#   compliance: changeable_for_days(유예 기간, 최소 3일)가 지나면 누구도(AWS도) 잠금을 바꾸거나 풀 수 없고,
#     복구 지점이 남아 있는 보관소는 지울 수 없다. 1/23 전부 삭제와 맞지 않아 쓰지 않는다.
# 사전 점검처럼 같은 날 지울 계정은 enable_backup_vault_lock = false로 둔다.
# 출처: AWS Backup 개발자 안내서 "AWS Backup Vault Lock", Terraform aws_backup_vault_lock_configuration
resource "aws_backup_vault_lock_configuration" "this" {
  count               = var.enable_backup && var.enable_backup_vault_lock ? 1 : 0
  backup_vault_name   = aws_backup_vault.this[0].name
  min_retention_days  = var.backup_retention_days
  max_retention_days  = 35
  changeable_for_days = var.backup_vault_lock_mode == "compliance" ? var.backup_vault_lock_changeable_days : null
}

# Aurora가 켜져 있는 평일 근무시간(12:00 KST)에 하루 한 번 찍는다
resource "aws_backup_plan" "this" {
  count = var.enable_backup ? 1 : 0
  tags  = { Component = "security" }
  name  = "${local.name}-rds"

  rule {
    rule_name         = "weekday-noon"
    target_vault_name = aws_backup_vault.this[0].name
    schedule          = "cron(0 3 ? * MON-FRI *)" # UTC 03:00 = KST 12:00
    start_window      = 60
    completion_window = 180

    lifecycle {
      delete_after = var.backup_retention_days
    }
  }
}

data "aws_iam_policy_document" "backup_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["backup.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "backup" {
  count              = var.enable_backup ? 1 : 0
  name               = "${local.name}-backup"
  assume_role_policy = data.aws_iam_policy_document.backup_assume.json
}

resource "aws_iam_role_policy_attachment" "backup" {
  for_each = var.enable_backup ? toset([
    "arn:aws:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForBackup",
    "arn:aws:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForRestores",
  ]) : toset([])
  role       = aws_iam_role.backup[0].name
  policy_arn = each.value
}

resource "aws_backup_selection" "rds" {
  count        = var.enable_backup ? 1 : 0
  name         = "${local.name}-rds"
  plan_id      = aws_backup_plan.this[0].id
  iam_role_arn = aws_iam_role.backup[0].arn
  resources    = [aws_rds_cluster.this.arn]
}

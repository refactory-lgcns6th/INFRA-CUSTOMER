# documents : 견적서 원본(차수별 전부), 메일 원문, 에이전트 탐색 원문
# mirror    : 중앙에서 받은 Parquet 묶음을 적재 전 잠시 두는 곳
# audit     : 앱 감사 로그 (백엔드는 쓰기만, 1년 보관, 앱 역할의 삭제는 버킷 정책으로 거부)
# es-snapshots : Elasticsearch 스냅샷(운영 로그·검색 사본, 30일). 원본은 Aurora라 지워져도 다시 만들 수 있다
# sbom      : 이미지별 SBOM (Jenkins 5단계)
locals {
  buckets = {
    documents    = "${local.name}-documents-${local.account_id}"
    mirror       = "${local.name}-mirror-${local.account_id}"
    audit        = "${local.name}-audit-${local.account_id}"
    es-snapshots = "${local.name}-es-snapshots-${local.account_id}"
    sbom         = "${local.name}-sbom-${local.account_id}"
  }
}

resource "aws_s3_bucket" "this" {
  for_each = local.buckets
  # sbom은 CI 산출물이라 ci로 따로 잰다
  tags   = { Component = each.key == "sbom" ? "ci" : "storage" }
  bucket = each.value
  # 객체(버전 포함)가 남아 있어도 destroy로 지운다. 사전 점검·1/23 삭제 때만 true
  force_destroy = var.force_destroy_data
}

resource "aws_s3_bucket_public_access_block" "this" {
  for_each = aws_s3_bucket.this
  bucket   = each.value.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "this" {
  for_each = aws_s3_bucket.this
  bucket   = each.value.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  for_each = aws_s3_bucket.this
  bucket   = each.value.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# 견적서는 차수별로 모두 남긴다(덮어써도 이전 판이 남게). 감사 로그·SBOM도 덮어써지지 않게 버전 보관
moved {
  from = aws_s3_bucket_versioning.documents
  to   = aws_s3_bucket_versioning.this["documents"]
}

resource "aws_s3_bucket_versioning" "this" {
  for_each = toset(["documents", "audit", "sbom"])
  bucket   = aws_s3_bucket.this[each.key].id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "mirror" {
  bucket = aws_s3_bucket.this["mirror"].id
  rule {
    id     = "expire-staging"
    status = "Enabled"
    filter {}
    expiration {
      days = 14
    }
  }
}

# 스냅샷 정책(SLM)도 30일 뒤 지우지만, 설정이 빠져도 쌓이지 않게 버킷에서 한 번 더 지운다
resource "aws_s3_bucket_lifecycle_configuration" "es_snapshots" {
  bucket = aws_s3_bucket.this["es-snapshots"].id
  rule {
    id     = "expire-snapshots"
    status = "Enabled"
    filter {}
    expiration {
      days = var.es_snapshot_retention_days
    }
  }
}

# ---------- 감사 로그: 1년 보관, 앱 역할은 지울 수 없다 ----------
# 감사·보안 로그 보존 1년(요구사항 NFR-RET-001·ISO-001 가정값). 수명 주기 만료는 S3가 하므로 아래 거부와 상관없다.
resource "aws_s3_bucket_lifecycle_configuration" "audit" {
  bucket = aws_s3_bucket.this["audit"].id
  rule {
    id     = "expire-audit"
    status = "Enabled"
    filter {}
    expiration {
      days = var.audit_retention_days
    }
    noncurrent_version_expiration {
      noncurrent_days = var.audit_retention_days
    }
  }
}

data "aws_iam_policy_document" "audit_bucket" {
  statement {
    sid       = "DenyDeleteByAppRoles"
    effect    = "Deny"
    actions   = local.log_bucket_protected_actions
    resources = [aws_s3_bucket.this["audit"].arn, "${aws_s3_bucket.this["audit"].arn}/*"]
    principals {
      type        = "AWS"
      identifiers = local.app_role_arns
    }
  }

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.this["audit"].arn, "${aws_s3_bucket.this["audit"].arn}/*"]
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

resource "aws_s3_bucket_policy" "audit" {
  bucket = aws_s3_bucket.this["audit"].id
  policy = data.aws_iam_policy_document.audit_bucket.json
}

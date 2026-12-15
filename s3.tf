# documents : 견적서 원본(차수별 전부), 메일 원문, 에이전트 탐색 원문
# mirror    : 중앙에서 받은 Parquet 묶음을 적재 전 잠시 두는 곳
# audit     : 앱 감사 로그 (백엔드는 쓰기만)
# loki      : 앱 로그 저장 (Loki)
# sbom      : 이미지별 SBOM (Jenkins 5단계)
locals {
  buckets = {
    documents = "${local.name}-documents-${local.account_id}"
    mirror    = "${local.name}-mirror-${local.account_id}"
    audit     = "${local.name}-audit-${local.account_id}"
    loki      = "${local.name}-loki-${local.account_id}"
    sbom      = "${local.name}-sbom-${local.account_id}"
  }
}

resource "aws_s3_bucket" "this" {
  for_each = local.buckets
  tags     = { Component = "storage" }
  bucket   = each.value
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

# Loki도 자체 보관 기간(compactor)을 두지만, 설정이 빠져도 쌓이지 않게 버킷에서 한 번 더 지운다
resource "aws_s3_bucket_lifecycle_configuration" "loki" {
  bucket = aws_s3_bucket.this["loki"].id
  rule {
    id     = "expire-logs"
    status = "Enabled"
    filter {}
    expiration {
      days = var.loki_s3_retention_days
    }
  }
}

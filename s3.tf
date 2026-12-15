# documents : 견적서 원본(차수별 전부), 메일 원문, 에이전트 탐색 원문
# mirror    : 중앙에서 받은 Parquet 묶음을 적재 전 잠시 두는 곳
locals {
  buckets = {
    documents = "${local.name}-documents-${local.account_id}"
    mirror    = "${local.name}-mirror-${local.account_id}"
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

# 견적서는 차수별로 모두 남긴다(덮어써도 이전 판이 남게)
resource "aws_s3_bucket_versioning" "documents" {
  bucket = aws_s3_bucket.this["documents"].id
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

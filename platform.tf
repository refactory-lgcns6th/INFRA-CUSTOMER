# ---------- ECR: 앱 이미지 ----------
locals {
  # mirror = 동기화 작업(중앙 변경분 받기). 이름은 그대로 둔다
  app_images = ["backend", "frontend", "agent", "mirror", "erp-adapter", "crawler"]
}

resource "aws_ecr_repository" "app" {
  for_each             = toset(local.app_images)
  tags                 = { Component = "storage" }
  name                 = "${local.name}/${each.key}"
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_ecr_lifecycle_policy" "app" {
  for_each   = aws_ecr_repository.app
  repository = each.value.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "최근 이미지 20개만 남김"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 20 }
      action       = { type = "expire" }
    }]
  })
}

# ---------- Secrets Manager: 자리만 (값은 코드에 넣지 않음) ----------
resource "aws_secretsmanager_secret" "erp" {
  tags        = { Component = "storage" }
  name        = "${local.name}/erp"
  description = "ERP API 주소·키"
}

resource "aws_secretsmanager_secret" "central" {
  tags        = { Component = "storage" }
  name        = "${local.name}/central"
  description = "중앙 배포 API 주소와 이 고객사의 키"
}

resource "aws_secretsmanager_secret" "web_search" {
  tags        = { Component = "storage" }
  name        = "${local.name}/web-search"
  description = "메타데이터 탐색용 웹 검색 API 키"
}

# ---------- CloudWatch: 앱 로그 ----------
resource "aws_cloudwatch_log_group" "app" {
  for_each          = toset(["backend", "agent", "mirror", "event-handler", "scheduler", "erp-adapter", "crawler"])
  tags              = { Component = "storage" }
  name              = "/${local.name}/${each.key}"
  retention_in_days = var.log_retention_days
}

# ---------- 예산 ----------
resource "aws_budgets_budget" "monthly" {
  name         = "${local.name}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.budget_limit_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  dynamic "notification" {
    for_each = length(var.budget_emails) > 0 ? [
      { type = "ACTUAL", threshold = 80 },
      { type = "FORECASTED", threshold = 100 },
    ] : []
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value.threshold
      threshold_type             = "PERCENTAGE"
      notification_type          = notification.value.type
      subscriber_email_addresses = var.budget_emails
    }
  }
}

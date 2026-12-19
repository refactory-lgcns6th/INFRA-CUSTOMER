# ---------- ECR: 앱 이미지 ----------
locals {
  # mirror = 동기화 작업(중앙 변경분 받기). 이름은 그대로 둔다
  app_images = ["backend", "frontend", "agent", "mirror", "erp-adapter", "crawler"]
}

resource "aws_ecr_repository" "app" {
  for_each             = toset(local.app_images)
  tags                 = { Component = "ci" } # CI가 올리는 이미지 저장소
  name                 = "${local.name}/${each.key}"
  image_tag_mutability = "IMMUTABLE"
  # 이미지가 남아 있어도 destroy로 지운다(force_destroy_data, 사전 점검·1/23 삭제 때만 true)
  force_delete = var.force_destroy_data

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
  tags                    = { Component = "storage" }
  name                    = "${local.name}/erp"
  recovery_window_in_days = var.secret_recovery_window_days
  description             = "ERP API 주소·키"
}

resource "aws_secretsmanager_secret" "central" {
  tags                    = { Component = "storage" }
  name                    = "${local.name}/central"
  recovery_window_in_days = var.secret_recovery_window_days
  description             = "중앙 배포 API 주소와 이 고객사의 키"
}

resource "aws_secretsmanager_secret" "slack" {
  tags                    = { Component = "storage" }
  name                    = "${local.name}/slack"
  recovery_window_in_days = var.secret_recovery_window_days
  description             = "관측 경보용 Slack 웹훅 주소"
}

# Argo CD 배포 알림용 Slack 봇 토큰. JSON {"slack-token": "xoxb-..."} (chat:write 권한 앱).
# venfit-deploy가 argocd 네임스페이스의 Secret argocd-notifications-secret으로 가져온다(secret-reader-argocd).
resource "aws_secretsmanager_secret" "slack_deploy" {
  tags                    = { Component = "storage" }
  name                    = "${local.name}/slack-deploy"
  recovery_window_in_days = var.secret_recovery_window_days
  description             = "Argo CD 배포 알림용 Slack 봇 토큰(JSON 키 slack-token)"
}

resource "aws_secretsmanager_secret" "web_search" {
  tags                    = { Component = "storage" }
  name                    = "${local.name}/web-search"
  recovery_window_in_days = var.secret_recovery_window_days
  description             = "메타데이터 탐색용 웹 검색 API 키"
}

# Grafana 관리자 계정. 차트가 동기화마다 비밀번호를 새로 만들지 않도록 여기서 한 번 만든다.
# 값은 state에도 남는다. 출력하지 않는다. venfit-deploy의 ExternalSecret grafana-admin이 읽는다.
resource "random_password" "grafana_admin" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "grafana_admin" {
  tags                    = { Component = "storage" }
  name                    = "${local.name}/grafana-admin"
  recovery_window_in_days = var.secret_recovery_window_days
  description             = "Grafana 관리자 계정(admin-user, admin-password)"
}

resource "aws_secretsmanager_secret_version" "grafana_admin" {
  secret_id = aws_secretsmanager_secret.grafana_admin.id
  secret_string = jsonencode({
    "admin-user"     = "admin"
    "admin-password" = random_password.grafana_admin.result
  })
}

# Valkey(Redis 대체, 작업 지시 v8) 비밀번호. venfit-deploy의 Valkey 파드(venfit-agent)와 클라이언트(에이전트, 백엔드)가
# ExternalSecret valkey로 읽는다. 값은 state에도 남는다. 출력하지 않는다.
resource "random_password" "valkey" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "valkey" {
  tags                    = { Component = "storage" }
  name                    = "${local.name}/valkey"
  recovery_window_in_days = var.secret_recovery_window_days
  description             = "클러스터 안 Valkey 비밀번호(password)"
}

resource "aws_secretsmanager_secret_version" "valkey" {
  secret_id     = aws_secretsmanager_secret.valkey.id
  secret_string = jsonencode({ password = random_password.valkey.result })
}

# ---------- 로그 ----------
# 앱 로그는 CloudWatch가 아니라 클러스터 안 Elasticsearch(ECK, 30일)에 둔다(아키텍처 v2.6, Loki 대신).
# 스냅샷은 S3 es-snapshots 버킷(30일). ES 자체(Elasticsearch·Kibana CR)는 venfit-deploy가 배포한다.
# CloudWatch에는 AWS가 만드는 로그(VPC 흐름 로그, EKS 제어부, CloudTrail)만 쌓는다.

# ---------- 예산 ----------
# 신청서 v17(264.44 USD)이 1/12~1/22 전체 사용 기간 금액이라 한 달 예산을 270으로 둔다.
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

# ---------- 파드 우선순위 (install_k8s_addons 일 때) ----------
# 영역 하나가 멈춰 노드가 모자라면 업무 파드를 먼저 살린다. 앱 매니페스트는 priorityClassName으로 고른다.
#   venfit-business : 웹·백엔드, 에이전트, ERP 어댑터, 동기화(mirror), Valkey
#   venfit-platform : Jenkins, Argo CD, 관측(Fluent Bit·Loki·Grafana·Phoenix), 점검(Falco·Trivy Operator)
locals {
  priority_classes = {
    "venfit-business" = { value = 100000, description = "벤핏 업무 파드: 웹·백엔드, 에이전트, ERP 어댑터, 동기화, Valkey" }
    "venfit-platform" = { value = 10000, description = "운영 도구: Jenkins, Argo CD, 관측, 점검. 노드가 모자라면 업무 파드에 자리를 내준다" }
  }
}

resource "kubernetes_priority_class_v1" "this" {
  for_each = var.install_k8s_addons ? local.priority_classes : {}

  metadata {
    name = each.key
  }
  value          = each.value.value
  global_default = false
  description    = each.value.description

  depends_on = [module.eks]
}

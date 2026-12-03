# ---------- SQS: PR 등록 완료 이벤트 -> 이벤트 처리기 -> 업체 조회 자동 실행 ----------
resource "aws_sqs_queue" "pr_events_dlq" {
  name                      = "${local.name}-pr-events-dlq"
  message_retention_seconds = 1209600
}

resource "aws_sqs_queue" "pr_events" {
  name                       = "${local.name}-pr-events"
  visibility_timeout_seconds = 300
  message_retention_seconds  = 345600
  sqs_managed_sse_enabled    = true

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.pr_events_dlq.arn
    maxReceiveCount     = 5
  })
}

# ---------- SES: 벤핏 메일함 (견적요청·협상 발송) ----------
# 도메인이 정해지면 ses_domain 에 넣는다. DNS에 DKIM 레코드 3개를 등록해야 발송된다.
# 처음엔 SES 샌드박스라 인증된 주소로만 보낼 수 있다(운영 전 해제 요청).
# 업체 회신 수신(수신 규칙 -> S3)은 리전 지원 여부를 확인한 뒤 붙인다.
resource "aws_sesv2_email_identity" "domain" {
  count          = var.ses_domain != "" ? 1 : 0
  email_identity = var.ses_domain
}

# ---------- Cognito: 회사 SSO 연동, 사번 토큰 ----------
# 회사 SSO(SAML/OIDC) 공급자는 고객사 IdP 정보가 정해지면 aws_cognito_identity_provider 로 붙인다.
resource "aws_cognito_user_pool" "this" {
  name = local.name

  admin_create_user_config {
    allow_admin_create_user_only = true
  }

  schema {
    name                = "employee_no"
    attribute_data_type = "String"
    mutable             = true
    string_attribute_constraints {
      min_length = 1
      max_length = 32
    }
  }

  password_policy {
    minimum_length    = 12
    require_lowercase = true
    require_numbers   = true
    require_symbols   = false
    require_uppercase = true
  }
}

resource "aws_cognito_user_pool_client" "web" {
  name         = "${local.name}-web"
  user_pool_id = aws_cognito_user_pool.this.id

  generate_secret                      = false
  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["code"]
  allowed_oauth_scopes                 = ["openid", "email", "profile"]
  callback_urls                        = var.cognito_callback_urls
  supported_identity_providers         = ["COGNITO"]
}

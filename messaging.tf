# ---------- SQS: PR 등록 완료 이벤트 -> 이벤트 처리기 -> 업체 조회 자동 실행 ----------
resource "aws_sqs_queue" "pr_events_dlq" {
  tags                      = { Component = "messaging" }
  name                      = "${local.name}-pr-events-dlq"
  message_retention_seconds = 1209600
}

resource "aws_sqs_queue" "pr_events" {
  tags                       = { Component = "messaging" }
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
  tags           = { Component = "messaging" }
  email_identity = var.ses_domain
}

# ---------- 로그인 ----------
# 로그인은 고객사 SSO(OIDC/SAML)를 쓴다. 시연은 Keycloak(demo_onprem)으로 한다. Cognito는 쓰지 않는다.

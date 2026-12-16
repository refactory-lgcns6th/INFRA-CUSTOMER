# ---------- SQS: PR 등록 완료 이벤트 -> 이벤트 처리기 -> 업체 조회 자동 실행 ----------
resource "aws_sqs_queue" "pr_events_dlq" {
  tags                      = { Component = "messaging" }
  name                      = "${local.name}-pr-events-dlq"
  message_retention_seconds = 1209600
  sqs_managed_sse_enabled   = true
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

# ---------- 로그인·메일 ----------
# 로그인은 고객사 SSO(OIDC)를 쓴다(시연: Keycloak). Cognito는 쓰지 않는다.
# 메일은 고객사 메일 시스템으로 보낸다(시연: 시연 EC2 메일 서버). SES는 쓰지 않는다.
# 온프레미스(ERP·메일)로 가는 통신은 ERP 어댑터만 한다.

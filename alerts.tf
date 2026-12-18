# ---------- AWS 이벤트 → Slack ----------
# GuardDuty 탐지와 AWS Backup 실패를 EventBridge가 Slack 수신 웹훅으로 바로 보낸다(API 대상).
# Lambda·SNS 없이 EventBridge만 쓴다: 코드가 없고, 요금은 호출 100만 건당 0.20 USD 수준이다.
# 웹훅 주소는 비밀이라 코드에 두지 않는다. envs/<환경>.tfvars(커밋 금지)의 aws_alert_slack_webhook_url로 넣고,
# 비우면 이 파일의 자원을 만들지 않는다. 주소는 state에 남는다(VPN 사전 공유 키와 같다. state 버킷은 비공개·암호화).
# 출처: https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-api-destinations.html
#       https://docs.aws.amazon.com/guardduty/latest/ug/guardduty_findings_eventbridge.html
#       https://docs.aws.amazon.com/aws-backup/latest/devguide/eventbridge.html
locals {
  # 주소가 있는지만 본다(주소 자체는 민감 값으로 남는다)
  aws_alerts_enabled = nonsensitive(var.aws_alert_slack_webhook_url != "")

  aws_alert_rules = {
    guardduty = {
      description = "GuardDuty 탐지(심각도 ${var.guardduty_alert_min_severity} 이상)"
      pattern = {
        source        = ["aws.guardduty"]
        "detail-type" = ["GuardDuty Finding"]
        detail        = { severity = [{ numeric = [">=", var.guardduty_alert_min_severity] }] }
      }
      paths    = { severity = "$.detail.severity", type = "$.detail.type", title = "$.detail.title" }
      template = "{\"text\": \":rotating_light: [${local.name}] GuardDuty 심각도 <severity> <type>: <title>\"}"
    }
    backup = {
      description = "AWS Backup 작업 실패·중단·만료"
      pattern = {
        source        = ["aws.backup"]
        "detail-type" = ["Backup Job State Change"]
        detail        = { state = ["FAILED", "ABORTED", "EXPIRED"] }
      }
      paths    = { state = "$.detail.state", job = "$.detail.backupJobId" }
      template = "{\"text\": \":warning: [${local.name}] AWS Backup 작업 <state>: <job>\"}"
    }
  }
}

# API 대상은 연결(인증)을 꼭 요구한다. Slack 수신 웹훅은 주소 자체가 인증이라 헤더 값은 쓰이지 않는다.
resource "aws_cloudwatch_event_connection" "slack" {
  count              = local.aws_alerts_enabled ? 1 : 0
  name               = "${local.name}-slack"
  description        = "Slack 수신 웹훅(주소가 인증이라 이 헤더는 쓰이지 않는다)"
  authorization_type = "API_KEY"
  auth_parameters {
    api_key {
      key   = "X-Venfit-Alert"
      value = "slack-incoming-webhook"
    }
  }
}

resource "aws_cloudwatch_event_api_destination" "slack" {
  count                            = local.aws_alerts_enabled ? 1 : 0
  name                             = "${local.name}-slack"
  connection_arn                   = aws_cloudwatch_event_connection.slack[0].arn
  invocation_endpoint              = var.aws_alert_slack_webhook_url
  http_method                      = "POST"
  invocation_rate_limit_per_second = 1
}

data "aws_iam_policy_document" "events_slack_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "events_slack" {
  count = local.aws_alerts_enabled ? 1 : 0
  statement {
    actions   = ["events:InvokeApiDestination"]
    resources = [aws_cloudwatch_event_api_destination.slack[0].arn]
  }
}

resource "aws_iam_role" "events_slack" {
  count              = local.aws_alerts_enabled ? 1 : 0
  name               = "${local.name}-events-slack"
  assume_role_policy = data.aws_iam_policy_document.events_slack_assume.json
  tags               = { Component = "security" }
}

resource "aws_iam_role_policy" "events_slack" {
  count  = local.aws_alerts_enabled ? 1 : 0
  name   = "invoke-slack"
  role   = aws_iam_role.events_slack[0].id
  policy = data.aws_iam_policy_document.events_slack[0].json
}

resource "aws_cloudwatch_event_rule" "aws_alert" {
  for_each      = { for k, v in local.aws_alert_rules : k => v if local.aws_alerts_enabled }
  name          = "${local.name}-alert-${each.key}"
  description   = each.value.description
  event_pattern = jsonencode(each.value.pattern)
  tags          = { Component = "security" }
}

resource "aws_cloudwatch_event_target" "aws_alert" {
  for_each  = aws_cloudwatch_event_rule.aws_alert
  rule      = each.value.name
  target_id = "slack"
  arn       = aws_cloudwatch_event_api_destination.slack[0].arn
  role_arn  = aws_iam_role.events_slack[0].arn

  input_transformer {
    input_paths    = local.aws_alert_rules[each.key].paths
    input_template = local.aws_alert_rules[each.key].template
  }

  retry_policy {
    maximum_event_age_in_seconds = 3600
    maximum_retry_attempts       = 3
  }
}

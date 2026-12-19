# 평일 근무시간(09:00~18:00, Asia/Seoul)에만 켜는 자원
#   노드     : 08:50 desired 6(node_desired) / 18:00 desired 0 (ASG 예약 조정)
#   Aurora   : 08:40 시작 / 18:00 중지, 클러스터 단위(writer·reader 모두) (EventBridge Scheduler)
#              중지된 클러스터는 7일 뒤 자동으로 켜진다. 이 기간(평일만 끔)에는 해당 없음
#   시연 EC2 : 08:40 시작 / 18:00 중지 (EventBridge Scheduler, enable_demo_onprem 일 때)
# EKS 컨트롤 플레인, NAT 3개, ALB, VPN은 1/12~1/22 동안 계속 켜 둔다(1/23 전체 삭제).
# 이 기간에는 평일 공휴일이 없다.

locals {
  schedule_tz = "Asia/Seoul"
  # 노드 그룹 하나에 ASG 하나가 생긴다
  node_asg_name = module.eks.eks_managed_node_groups["default"].node_group_autoscaling_group_names[0]
}

# ---------- 노드: ASG 예약 조정 ----------
# EKS 모듈 v20은 노드 그룹의 desired_size 변경을 무시한다(ignore_changes).
# 그래서 apply를 다시 해도 스케줄이 바꾼 노드 수를 되돌리지 않는다.
resource "aws_autoscaling_schedule" "nodes_up" {
  count                  = var.enable_work_hours_schedule ? 1 : 0
  scheduled_action_name  = "${local.name}-nodes-up"
  autoscaling_group_name = local.node_asg_name
  recurrence             = "50 8 * * 1-5"
  time_zone              = local.schedule_tz
  min_size               = var.node_min
  max_size               = var.node_max
  desired_capacity       = var.node_desired
}

resource "aws_autoscaling_schedule" "nodes_down" {
  count                  = var.enable_work_hours_schedule ? 1 : 0
  scheduled_action_name  = "${local.name}-nodes-down"
  autoscaling_group_name = local.node_asg_name
  recurrence             = "0 18 * * 1-5"
  time_zone              = local.schedule_tz
  min_size               = 0
  max_size               = var.node_max
  desired_capacity       = 0
}

# ---------- Aurora·시연 EC2: EventBridge Scheduler (universal target) ----------
data "aws_iam_policy_document" "work_hours_scheduler_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "work_hours_scheduler" {
  count              = var.enable_work_hours_schedule ? 1 : 0
  name               = "${local.name}-work-hours-scheduler"
  assume_role_policy = data.aws_iam_policy_document.work_hours_scheduler_assume.json
}

# 해당 자원의 시작·중지 권한만 준다
data "aws_iam_policy_document" "work_hours_scheduler" {
  statement {
    sid       = "StartStopAurora"
    actions   = ["rds:StartDBCluster", "rds:StopDBCluster"]
    resources = [aws_rds_cluster.this.arn]
  }

  dynamic "statement" {
    for_each = var.enable_demo_onprem ? [1] : []
    content {
      sid       = "StartStopDemoOnprem"
      actions   = ["ec2:StartInstances", "ec2:StopInstances"]
      resources = [aws_instance.demo_onprem[0].arn]
    }
  }
}

resource "aws_iam_role_policy" "work_hours_scheduler" {
  count  = var.enable_work_hours_schedule ? 1 : 0
  name   = "start-stop"
  role   = aws_iam_role.work_hours_scheduler[0].id
  policy = data.aws_iam_policy_document.work_hours_scheduler.json
}

locals {
  # 시작·중지할 대상. input은 미리 JSON 문자열로 만들어 모든 항목의 타입을 같게 둔다
  # (조건식 `? {...} : {}`은 tflint가 타입을 맞추지 못해 for 필터로 쓴다)
  work_hours_targets = merge(
    {
      db-start = {
        cron  = "cron(40 8 ? * MON-FRI *)"
        arn   = "arn:aws:scheduler:::aws-sdk:rds:startDBCluster"
        input = jsonencode({ DbClusterIdentifier = aws_rds_cluster.this.cluster_identifier })
      }
      db-stop = {
        cron  = "cron(0 18 ? * MON-FRI *)"
        arn   = "arn:aws:scheduler:::aws-sdk:rds:stopDBCluster"
        input = jsonencode({ DbClusterIdentifier = aws_rds_cluster.this.cluster_identifier })
      }
    },
    {
      for k, v in {
        demo-onprem-start = "arn:aws:scheduler:::aws-sdk:ec2:startInstances"
        demo-onprem-stop  = "arn:aws:scheduler:::aws-sdk:ec2:stopInstances"
        } : k => {
        cron  = k == "demo-onprem-start" ? "cron(40 8 ? * MON-FRI *)" : "cron(0 18 ? * MON-FRI *)"
        arn   = v
        input = jsonencode({ InstanceIds = aws_instance.demo_onprem[*].id })
      } if var.enable_demo_onprem
    },
  )
}

resource "aws_scheduler_schedule" "work_hours" {
  for_each = var.enable_work_hours_schedule ? local.work_hours_targets : {}

  name                         = "${local.name}-${each.key}"
  schedule_expression          = each.value.cron
  schedule_expression_timezone = local.schedule_tz

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = each.value.arn
    role_arn = aws_iam_role.work_hours_scheduler[0].arn
    input    = each.value.input

    retry_policy {
      maximum_retry_attempts = 2
    }
  }
}

# 파드별 IAM 역할 (IRSA). 앱 파드는 노드 권한이 아니라 자기 서비스 계정 역할만 쓴다.
# 서비스 계정 이름(네임스페이스:이름)은 앱 배포 설정과 맞춘다.
locals {
  app_namespace = "venfit"
}

module "irsa_alb_controller" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.48"

  role_name                              = "${local.name}-alb-controller"
  attach_load_balancer_controller_policy = true

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["kube-system:aws-load-balancer-controller"]
    }
  }
}

module "irsa_ebs_csi" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.48"

  role_name             = "${local.name}-ebs-csi"
  attach_ebs_csi_policy = true

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["kube-system:ebs-csi-controller-sa"]
    }
  }
}

module "irsa_external_secrets" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.48"

  role_name                             = "${local.name}-external-secrets"
  attach_external_secrets_policy        = true
  external_secrets_secrets_manager_arns = ["arn:aws:secretsmanager:${var.region}:${local.account_id}:secret:${local.name}/*"]

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["external-secrets:external-secrets"]
    }
  }
}

# ---------- 에이전트 서비스: Bedrock 호출 (Claude Haiku 5.5만) ----------
# 서울(ap-northeast-2)은 Claude 모델을 Global 추론 프로필로만 제공한다.
# 앱은 모델 ID로 global.anthropic.claude-haiku-5-5 를 쓴다(bedrock-runtime).
# AWS 문서의 Global cross-Region inference IAM 예시(3단계)를 그대로 따른다:
#   1) 이 리전의 global 추론 프로필
#   2) 이 리전의 기반 모델 (그 프로필을 거칠 때만)
#   3) 리전 없는 기반 모델 ARN (그 프로필을 거칠 때만, RequestedRegion = unspecified)
# Converse·ConverseStream API도 InvokeModel·InvokeModelWithResponseStream 권한으로 확인한다.
locals {
  bedrock_actions = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
  bedrock_profiles = {
    for id in var.bedrock_model_ids :
    id => "arn:aws:bedrock:${var.region}:${local.account_id}:inference-profile/global.${id}"
  }
}

data "aws_iam_policy_document" "agent" {
  statement {
    sid       = "GlobalInferenceProfile"
    actions   = local.bedrock_actions
    resources = values(local.bedrock_profiles)
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
  }

  statement {
    sid       = "InRegionModelViaProfile"
    actions   = local.bedrock_actions
    resources = [for id in var.bedrock_model_ids : "arn:aws:bedrock:${var.region}::foundation-model/${id}"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
    condition {
      test     = "StringEquals"
      variable = "bedrock:InferenceProfileArn"
      values   = values(local.bedrock_profiles)
    }
  }

  statement {
    sid       = "GlobalModelViaProfile"
    actions   = local.bedrock_actions
    resources = [for id in var.bedrock_model_ids : "arn:aws:bedrock:::foundation-model/${id}"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = ["unspecified"]
    }
    condition {
      test     = "StringEquals"
      variable = "bedrock:InferenceProfileArn"
      values   = values(local.bedrock_profiles)
    }
  }
}

resource "aws_iam_policy" "agent" {
  name   = "${local.name}-agent"
  policy = data.aws_iam_policy_document.agent.json
}

module "irsa_agent" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.48"

  role_name        = "${local.name}-agent"
  role_policy_arns = { agent = aws_iam_policy.agent.arn }

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["${local.app_namespace}:agent"]
    }
  }
}

# ---------- 백엔드: SES 발송, SQS, S3 원문, 비밀 값 ----------
data "aws_iam_policy_document" "backend" {
  statement {
    sid       = "SendMail"
    actions   = ["ses:SendEmail", "ses:SendRawEmail"]
    resources = ["*"]
  }
  statement {
    sid       = "Events"
    actions   = ["sqs:SendMessage", "sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes", "sqs:ChangeMessageVisibility"]
    resources = [aws_sqs_queue.pr_events.arn, aws_sqs_queue.pr_events_dlq.arn]
  }
  statement {
    sid       = "Documents"
    actions   = ["s3:GetObject", "s3:PutObject"]
    resources = ["${aws_s3_bucket.this["documents"].arn}/*"]
  }
  statement {
    sid       = "ListDocuments"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.this["documents"].arn]
  }
}

resource "aws_iam_policy" "backend" {
  name   = "${local.name}-backend"
  policy = data.aws_iam_policy_document.backend.json
}

module "irsa_backend" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.48"

  role_name        = "${local.name}-backend"
  role_policy_arns = { backend = aws_iam_policy.backend.arn }

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["${local.app_namespace}:backend", "${local.app_namespace}:event-handler", "${local.app_namespace}:scheduler"]
    }
  }
}

# ---------- 미러링 작업: 중앙 묶음 받아 S3에 잠시 저장 ----------
data "aws_iam_policy_document" "mirror" {
  statement {
    sid       = "MirrorStaging"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.this["mirror"].arn}/*"]
  }
  statement {
    sid       = "ListMirror"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.this["mirror"].arn]
  }
}

resource "aws_iam_policy" "mirror" {
  name   = "${local.name}-mirror"
  policy = data.aws_iam_policy_document.mirror.json
}

module "irsa_mirror" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.48"

  role_name        = "${local.name}-mirror"
  role_policy_arns = { mirror = aws_iam_policy.mirror.arn }

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["${local.app_namespace}:mirror"]
    }
  }
}

# ---------- Jenkins 빌드 에이전트: 벤핏 앱 ECR 저장소에만 푸시 ----------
data "aws_iam_policy_document" "jenkins_push" {
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid = "PushAppImages"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
    ]
    resources = [for r in aws_ecr_repository.app : r.arn]
  }
}

resource "aws_iam_policy" "jenkins_push" {
  name   = "${local.name}-jenkins-push"
  policy = data.aws_iam_policy_document.jenkins_push.json
}

module "irsa_jenkins_push" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.48"

  role_name        = "${local.name}-jenkins-push"
  role_policy_arns = { jenkins_push = aws_iam_policy.jenkins_push.arn }

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["cicd:jenkins-push"]
    }
  }
}

# 파드별 IAM 역할 (IRSA). 앱 파드는 노드 권한이 아니라 자기 서비스 계정 역할만 쓴다.
# 서비스 계정 이름(네임스페이스:이름)은 앱 배포 설정과 맞춘다.
# 네임스페이스는 바깥으로 나가는 통신 규칙이 같은 것끼리 묶는다(클라우드 아키텍처 v2.0).
locals {
  # 감사·보안 로그 버킷에서 삭제를 명시적으로 거부할 앱 역할(irsa 모듈이 만드는 역할 전부)
  app_role_arns = concat(
    [
      module.irsa_agent.iam_role_arn,
      module.irsa_backend.iam_role_arn,
      module.irsa_mirror.iam_role_arn,
      module.irsa_jenkins_push.iam_role_arn,
      module.irsa_es_snapshot.iam_role_arn,
      module.irsa_grafana.iam_role_arn,
    ],
    [for m in module.irsa_secret_reader : m.iam_role_arn],
  )
  log_bucket_protected_actions = ["s3:DeleteObject", "s3:DeleteObjectVersion", "s3:PutLifecycleConfiguration", "s3:PutBucketPolicy", "s3:DeleteBucketPolicy"]

  namespaces = {
    app           = "venfit-app"    # 웹·백엔드, 동기화 작업(mirror), 이벤트 처리기, 스케줄러
    erp           = "venfit-erp"    # ERP 어댑터 (ERP와 통신하는 유일한 서비스)
    agent         = "venfit-agent"  # 에이전트, Valkey(Redis 대체)
    crawl         = "venfit-crawl"  # 웹 탐색
    observability = "observability" # Fluent Bit, Elasticsearch·Kibana(ECK), Grafana, Phoenix, Falco, Trivy Operator
  }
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

# ---------- 비밀 값: 네임스페이스마다 자기 비밀 값만 ----------
# External Secrets 컨트롤러에는 AWS 권한을 주지 않는다. 네임스페이스마다 SecretStore를 만들고
# auth.jwt.serviceAccountRef 로 그 네임스페이스의 서비스 계정 secret-reader 역할을 쓴다(README).
locals {
  secret_reader_arns = {
    app           = [aws_secretsmanager_secret.central.arn, aws_rds_cluster.this.master_user_secret[0].secret_arn, aws_secretsmanager_secret.db_endpoints.arn, aws_secretsmanager_secret.valkey.arn]
    agent         = [aws_secretsmanager_secret.valkey.arn] # Valkey 비밀번호만(에이전트 파드 역할은 여전히 Bedrock만)
    erp           = [aws_secretsmanager_secret.erp.arn]
    crawl         = [aws_secretsmanager_secret.web_search.arn]
    observability = [aws_secretsmanager_secret.slack.arn, aws_secretsmanager_secret.grafana_admin.arn]
    argocd        = [aws_secretsmanager_secret.slack_deploy.arn] # Argo CD 배포 알림 토큰
  }
  # secret-reader 역할을 둘 네임스페이스(업무·관측 + Argo CD)
  secret_reader_namespaces = merge(local.namespaces, { argocd = "argocd" })
}

data "aws_iam_policy_document" "secret_reader" {
  for_each = local.secret_reader_arns

  statement {
    sid       = "ReadOwnSecrets"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = each.value
  }
}

resource "aws_iam_policy" "secret_reader" {
  for_each = local.secret_reader_arns
  name     = "${local.name}-secret-reader-${each.key}"
  policy   = data.aws_iam_policy_document.secret_reader[each.key].json
}

module "irsa_secret_reader" {
  source   = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version  = "~> 5.48"
  for_each = local.secret_reader_arns

  role_name        = "${local.name}-secret-reader-${each.key}"
  role_policy_arns = { read = aws_iam_policy.secret_reader[each.key].arn }

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["${local.secret_reader_namespaces[each.key]}:secret-reader"]
    }
  }
}

# ---------- 에이전트 서비스: Bedrock 호출 ----------
# 모델 구성은 bedrock.tf. 에이전트 역할만 Bedrock을 부를 수 있고, 허용 목록(기본·상위·대체 모델) 밖은 거부된다.
# global: AWS 문서의 Global cross-Region inference IAM 예시(3단계)를 따른다.
#   1) 이 리전의 global 추론 프로필
#   2) 이 리전의 기반 모델 (그 프로필을 거칠 때만)
#   3) 리전 없는 기반 모델 ARN (그 프로필을 거칠 때만, RequestedRegion = unspecified)
# regional: 이 리전(서울)의 기반 모델만 허용한다. 다른 리전으로 나가는 프로필은 허용하지 않는다.
# 애플리케이션 추론 프로필(비용 구분용)은 그 ARN을 허용하고, global이면 1)~3)의 프로필 조건에도 넣는다.
# Converse·ConverseStream API도 InvokeModel·InvokeModelWithResponseStream 권한으로 확인한다.
data "aws_iam_policy_document" "agent" {
  dynamic "statement" {
    for_each = local.bedrock_global ? [1] : []
    content {
      sid       = "GlobalInferenceProfile"
      actions   = local.bedrock_actions
      resources = values(local.bedrock_global_profiles)
      condition {
        test     = "StringEquals"
        variable = "aws:RequestedRegion"
        values   = [var.region]
      }
    }
  }

  dynamic "statement" {
    for_each = local.bedrock_global ? [1] : []
    content {
      sid       = "InRegionModelViaGlobalProfile"
      actions   = local.bedrock_actions
      resources = [for id in local.bedrock_allowed_ids : "arn:aws:bedrock:${var.region}::foundation-model/${id}"]
      condition {
        test     = "StringEquals"
        variable = "aws:RequestedRegion"
        values   = [var.region]
      }
      condition {
        test     = "StringEquals"
        variable = "bedrock:InferenceProfileArn"
        values   = local.bedrock_global_profile_condition
      }
    }
  }

  dynamic "statement" {
    for_each = local.bedrock_global ? [1] : []
    content {
      sid       = "GlobalModelViaProfile"
      actions   = local.bedrock_actions
      resources = [for id in local.bedrock_allowed_ids : "arn:aws:bedrock:::foundation-model/${id}"]
      condition {
        test     = "StringEquals"
        variable = "aws:RequestedRegion"
        values   = ["unspecified"]
      }
      condition {
        test     = "StringEquals"
        variable = "bedrock:InferenceProfileArn"
        values   = local.bedrock_global_profile_condition
      }
    }
  }

  dynamic "statement" {
    for_each = local.bedrock_global ? [] : [1]
    content {
      sid       = "RegionalModelOnly"
      actions   = local.bedrock_actions
      resources = values(local.bedrock_regional_models)
      condition {
        test     = "StringEquals"
        variable = "aws:RequestedRegion"
        values   = [var.region]
      }
    }
  }

  dynamic "statement" {
    for_each = var.enable_bedrock_app_profiles ? [1] : []
    content {
      sid       = "ApplicationInferenceProfiles"
      actions   = local.bedrock_actions
      resources = local.bedrock_app_profile_arns
      condition {
        test     = "StringEquals"
        variable = "aws:RequestedRegion"
        values   = [var.region]
      }
    }
  }
}

resource "aws_iam_policy" "agent" {
  name   = "${local.name}-agent"
  policy = data.aws_iam_policy_document.agent.json

  lifecycle {
    precondition {
      condition     = length(var.bedrock_model_ids) > 0
      error_message = "bedrock_model_ids에 모델이 하나 이상 있어야 한다."
    }
  }
}

module "irsa_agent" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.48"

  role_name        = "${local.name}-agent"
  role_policy_arns = { agent = aws_iam_policy.agent.arn }

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["${local.namespaces.agent}:agent"]
    }
  }
}

# ---------- 백엔드: SQS, S3 원문, 감사 로그 ----------
# 메일은 SES가 아니라 ERP 어댑터가 고객사 메일 서버로 보낸다(AWS 권한 필요 없음)
data "aws_iam_policy_document" "backend" {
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
  # 감사 로그는 쓰기만 한다(읽기·지우기 없음)
  statement {
    sid       = "WriteAuditLog"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.this["audit"].arn}/*"]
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
      namespace_service_accounts = ["${local.namespaces.app}:backend", "${local.namespaces.app}:event-handler", "${local.namespaces.app}:scheduler"]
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
      namespace_service_accounts = ["${local.namespaces.app}:mirror"]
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
  # 5단계 SBOM 보관. 쓰기만 한다
  statement {
    sid       = "WriteSbom"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.this["sbom"].arn}/*"]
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

# ---------- 관측: Elasticsearch 스냅샷(S3 es-snapshots 버킷) ----------
# ES 파드(ECK)의 서비스 계정 observability:elasticsearch 가 쓴다. 권한 목록은 ES repository-s3 문서의 권장 정책.
# 출처: https://www.elastic.co/docs/deploy-manage/tools/snapshot-and-restore/s3-repository
data "aws_iam_policy_document" "es_snapshot" {
  statement {
    sid       = "SnapshotBucket"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation", "s3:ListBucketMultipartUploads", "s3:ListBucketVersions"]
    resources = [aws_s3_bucket.this["es-snapshots"].arn]
  }
  statement {
    sid       = "SnapshotObjects"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"]
    resources = ["${aws_s3_bucket.this["es-snapshots"].arn}/*"]
  }
}

resource "aws_iam_policy" "es_snapshot" {
  name   = "${local.name}-es-snapshot"
  policy = data.aws_iam_policy_document.es_snapshot.json
}

module "irsa_es_snapshot" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.48"

  role_name        = "${local.name}-es-snapshot"
  role_policy_arns = { es_snapshot = aws_iam_policy.es_snapshot.arn }

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["${local.namespaces.observability}:elasticsearch"]
    }
  }
}

# ---------- 관측: Grafana(CloudWatch 지표 읽기) ----------
# Grafana CloudWatch 데이터 소스 문서의 "Metrics-only permissions" 예시 그대로
data "aws_iam_policy_document" "grafana" {
  statement {
    sid = "AllowReadingMetricsFromCloudWatch"
    actions = [
      "cloudwatch:DescribeAlarmsForMetric",
      "cloudwatch:DescribeAlarmHistory",
      "cloudwatch:DescribeAlarms",
      "cloudwatch:ListMetrics",
      "cloudwatch:GetMetricData",
      "cloudwatch:GetInsightRuleReport",
    ]
    resources = ["*"]
  }
  statement {
    sid       = "AllowReadingTagsInstancesRegionsFromEC2"
    actions   = ["ec2:DescribeTags", "ec2:DescribeInstances", "ec2:DescribeRegions"]
    resources = ["*"]
  }
  statement {
    sid       = "AllowReadingResourcesForTags"
    actions   = ["tag:GetResources"]
    resources = ["*"]
  }
  statement {
    sid       = "AllowReadingResourceMetricsFromPerformanceInsights"
    actions   = ["pi:GetResourceMetrics"]
    resources = ["*"]
  }
}

resource "aws_iam_policy" "grafana" {
  name   = "${local.name}-grafana"
  policy = data.aws_iam_policy_document.grafana.json
}

module "irsa_grafana" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.48"

  role_name        = "${local.name}-grafana"
  role_policy_arns = { grafana = aws_iam_policy.grafana.arn }

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["${local.namespaces.observability}:grafana"]
    }
  }
}

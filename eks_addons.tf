# 클러스터 위에 까는 공통 구성요소. 앱(BE·FE·에이전트)은 여기서 설치하지 않는다.
# 순서: 1) install_k8s_addons = false 로 apply (클러스터 생성)
#       2) true 로 바꿔 다시 apply (Helm 설치)
# OTel Collector·Phoenix 같은 관측 도구는 앱 배포 설정과 함께 둔다.
resource "helm_release" "alb_controller" {
  count      = var.install_k8s_addons ? 1 : 0
  name       = "aws-load-balancer-controller"
  namespace  = "kube-system"
  repository = "https://aws.github.io/eks-charts"
  chart      = "aws-load-balancer-controller"
  version    = "1.17.1" # 컨트롤러 v2.17.1. 3.x는 CRD 별도 적용과 IAM 정책 추가가 필요해 보류

  set {
    name  = "clusterName"
    value = module.eks.cluster_name
  }
  set {
    name  = "vpcId"
    value = module.vpc.vpc_id
  }
  set {
    name  = "region"
    value = var.region
  }
  set {
    name  = "serviceAccount.name"
    value = "aws-load-balancer-controller"
  }
  set {
    name  = "serviceAccount.annotations.eks\\.amazonaws\\.com/role-arn"
    value = module.irsa_alb_controller.iam_role_arn
  }
}

resource "helm_release" "external_secrets" {
  count            = var.install_k8s_addons ? 1 : 0
  name             = "external-secrets"
  namespace        = "external-secrets"
  create_namespace = true
  repository       = "https://charts.external-secrets.io"
  chart            = "external-secrets"
  version          = "2.15.0" # 앱 매니페스트는 apiVersion external-secrets.io/v1 을 쓴다

  set {
    name  = "serviceAccount.name"
    value = "external-secrets"
  }
  set {
    name  = "serviceAccount.annotations.eks\\.amazonaws\\.com/role-arn"
    value = module.irsa_external_secrets.iam_role_arn
  }
}

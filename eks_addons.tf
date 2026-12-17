# 클러스터 위에 까는 공통 구성요소. 앱(BE·FE·에이전트)은 여기서 설치하지 않는다.
# ALB 컨트롤러, External Secrets, EBS CSI(+gp3 StorageClass), Argo CD, Jenkins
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
  # 컨트롤러가 만드는 ALB·대상 그룹·보안 그룹에 붙는 비용 측정 태그
  set {
    name  = "defaultTags.Component"
    value = "alb"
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

  # 컨트롤러에는 AWS 권한을 주지 않는다. 비밀 값은 네임스페이스별 secret-reader 역할로 읽는다(irsa.tf)
}

# ---------- EBS CSI: Jenkins 영구 볼륨용 ----------
# 애드온 버전은 클러스터 버전의 기본값을 쓴다(지정하지 않음)
resource "aws_eks_addon" "ebs_csi" {
  count                    = var.install_k8s_addons ? 1 : 0
  tags                     = { Component = "eks" }
  cluster_name             = module.eks.cluster_name
  addon_name               = "aws-ebs-csi-driver"
  service_account_role_arn = module.irsa_ebs_csi.iam_role_arn
}

resource "kubernetes_storage_class_v1" "gp3" {
  count = var.install_k8s_addons ? 1 : 0

  metadata {
    name = "gp3"
  }

  storage_provisioner    = "ebs.csi.aws.com"
  reclaim_policy         = "Delete"
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true
  parameters = {
    type               = "gp3"
    encrypted          = "true"
    tagSpecification_1 = "Component=storage"
  }

  depends_on = [aws_eks_addon.ebs_csi]
}

# Jenkins 볼륨 전용: 비용을 Component = ci로 따로 잰다
resource "kubernetes_storage_class_v1" "gp3_ci" {
  count = var.install_k8s_addons ? 1 : 0

  metadata {
    name = "gp3-ci"
  }

  storage_provisioner    = "ebs.csi.aws.com"
  reclaim_policy         = "Delete"
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true
  parameters = {
    type               = "gp3"
    encrypted          = "true"
    tagSpecification_1 = "Component=ci"
  }

  depends_on = [aws_eks_addon.ebs_csi]
}

# ---------- Argo CD (GitOps) ----------
# 화면은 ClusterIP로만 둔다. 접속은 port-forward 등(README). 로그인 설정은 이번 범위 밖
resource "helm_release" "argocd" {
  count            = var.install_k8s_addons ? 1 : 0
  name             = "argo-cd"
  namespace        = "argocd"
  create_namespace = true
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = "10.20.12" # Argo CD v3.6.6

  set {
    name  = "server.service.type"
    value = "ClusterIP"
  }
  # 운영 도구 우선순위(platform.tf). 노드가 모자라면 업무 파드에 자리를 내준다
  set {
    name  = "global.priorityClassName"
    value = "venfit-platform"
  }

  depends_on = [kubernetes_priority_class_v1.this]
}

# ---------- Jenkins (CI) ----------
# 컨트롤러만 상주하고(executor 0), 빌드 에이전트는 kubernetes 플러그인이 필요할 때 파드로 띄운다.
# 에이전트 파드는 서비스 계정 cicd:jenkins-push 로 ECR에 푸시한다(irsa.tf).
# - 동시 빌드는 1개(agent.containerCap = 1): 노드 메모리 보호
# - 컨트롤러·에이전트 모두 PriorityClass venfit-platform
# - 업무 파드(라벨 venfit.io/tier = business)가 있는 노드는 피한다(podAntiAffinity, 가능하면).
#   업무 파드에 이 라벨을 다는 것은 앱 배포 설정(venfit-deploy) 몫이다(README "앱 팀에 전달할 것").
# - 컨트롤러 볼륨(gp3-ci 10Gi)은 처음 만든 영역에 묶인다. 컨트롤러는 그 영역 노드에만 뜬다.
locals {
  jenkins_avoid_business = {
    podAntiAffinity = {
      preferredDuringSchedulingIgnoredDuringExecution = [{
        weight = 100
        podAffinityTerm = {
          topologyKey       = "kubernetes.io/hostname"
          labelSelector     = { matchLabels = { "venfit.io/tier" = "business" } }
          namespaceSelector = {}
        }
      }]
    }
  }
}

resource "helm_release" "jenkins" {
  count            = var.install_k8s_addons ? 1 : 0
  name             = "jenkins"
  namespace        = "cicd"
  create_namespace = true
  repository       = "https://charts.jenkins.io"
  chart            = "jenkins"
  version          = "5.15.15" # Jenkins 2.580.3

  values = [yamlencode({
    controller = {
      priorityClassName = "venfit-platform"
      affinity          = local.jenkins_avoid_business
    }
    agent = {
      containerCap      = 1
      yamlMergeStrategy = "merge"
      yamlTemplate = yamlencode({
        spec = {
          priorityClassName = "venfit-platform"
          affinity          = local.jenkins_avoid_business
        }
      })
    }
  })]

  set {
    name  = "controller.serviceType"
    value = "ClusterIP"
  }
  set {
    name  = "controller.numExecutors"
    value = "0"
  }
  set {
    name  = "persistence.storageClass"
    value = kubernetes_storage_class_v1.gp3_ci[0].metadata[0].name
  }
  set {
    name  = "persistence.size"
    value = "10Gi"
  }
  set {
    name  = "serviceAccountAgent.create"
    value = "true"
  }
  set {
    name  = "serviceAccountAgent.name"
    value = "jenkins-push"
  }
  set {
    name  = "serviceAccountAgent.annotations.eks\\.amazonaws\\.com/role-arn"
    value = module.irsa_jenkins_push.iam_role_arn
  }

  depends_on = [kubernetes_priority_class_v1.this]
}

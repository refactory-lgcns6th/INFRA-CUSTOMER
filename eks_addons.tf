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

# 빌드 파드: jnlp(차트 기본) + buildkit + aws + trivy. 모두 사용자 1000(jnlp와 같게, 작업 공간을 같이 쓴다).
#   buildkit: BuildKit rootless(특권 없음). Kaniko(GoogleContainerTools)는 2025-06 보관되어 쓰지 않는다.
#             rootless는 seccomp·AppArmor를 풀어야 하고(unshare·mount), 쿠버네티스에는 systempaths=unconfined가 없어
#             --oci-worker-no-process-sandbox로 돈다(BuildKit 공식 쿠버네티스 예시와 같다). 컨테이너 밖 권한은 없다.
#   aws     : ECR 로그인(인증 파일을 /docker-config에 쓴다), SBOM을 S3 sbom에 올린다(IRSA jenkins-push)
#   trivy   : 올린 이미지의 SBOM(CycloneDX)과 취약점 목록
# 출처: https://github.com/moby/buildkit/blob/v0.35.2/docs/rootless.md, examples/kubernetes/job.rootless.yaml
locals {
  jenkins_build_images = {
    buildkit = "moby/buildkit:v0.35.2-rootless"        # https://hub.docker.com/r/moby/buildkit/tags (2026-12-10)
    aws      = "public.ecr.aws/aws-cli/aws-cli:2.44.2" # 사전 점검 매니페스트와 같다
    trivy    = "aquasec/trivy:0.77.0"                  # CI security 작업과 같은 버전
  }
  jenkins_build_common = {
    allowPrivilegeEscalation = false
    capabilities             = { drop = ["ALL"] }
  }
  jenkins_build_pod = {
    apiVersion = "v1"
    kind       = "Pod"
    spec = {
      priorityClassName = "venfit-platform"
      affinity          = local.jenkins_avoid_business
      securityContext = {
        runAsNonRoot   = true
        runAsUser      = 1000
        runAsGroup     = 1000
        fsGroup        = 1000
        seccompProfile = { type = "RuntimeDefault" }
      }
      containers = [
        {
          name  = "buildkit"
          image = local.jenkins_build_images.buildkit
          args  = ["--oci-worker-no-process-sandbox"]
          env = [
            { name = "DOCKER_CONFIG", value = "/docker-config" },
          ]
          # rootlesskit이 setuid 도구(newuidmap·newgidmap)로 사용자 이름공간을 만들므로
          # allowPrivilegeEscalation: false와 capabilities drop ALL을 두지 않는다(공식 예시와 같음). 사용자는 1000.
          securityContext = {
            readOnlyRootFilesystem = true
            seccompProfile         = { type = "Unconfined" }
            appArmorProfile        = { type = "Unconfined" }
          }
          volumeMounts = [
            { name = "buildkitd", mountPath = "/home/user/.local/share/buildkit" },
            { name = "run-user", mountPath = "/run/user/1000" },         # XDG_RUNTIME_DIR
            { name = "local-tmp", mountPath = "/home/user/.local/tmp" }, # TMPDIR
            { name = "tmp", mountPath = "/tmp" },
            { name = "docker-config", mountPath = "/docker-config" },
          ]
          resources = {
            requests = { cpu = "500m", memory = "1Gi" }
            limits   = { cpu = "2", memory = "3Gi" }
          }
        },
        {
          name    = "aws"
          image   = local.jenkins_build_images.aws
          command = ["sleep"]
          args    = ["infinity"]
          env = [
            { name = "HOME", value = "/tmp" },
            { name = "DOCKER_CONFIG", value = "/docker-config" },
          ]
          securityContext = merge(local.jenkins_build_common, { readOnlyRootFilesystem = true })
          volumeMounts = [
            { name = "docker-config", mountPath = "/docker-config" },
            { name = "tmp", mountPath = "/tmp" },
          ]
          resources = {
            requests = { cpu = "50m", memory = "128Mi" }
            limits   = { cpu = "500m", memory = "256Mi" }
          }
        },
        {
          name    = "trivy"
          image   = local.jenkins_build_images.trivy
          command = ["sleep"]
          args    = ["infinity"]
          env = [
            { name = "HOME", value = "/tmp" },
            { name = "DOCKER_CONFIG", value = "/docker-config" },
            { name = "TRIVY_CACHE_DIR", value = "/tmp/trivy" },
          ]
          securityContext = merge(local.jenkins_build_common, { readOnlyRootFilesystem = true })
          volumeMounts = [
            { name = "docker-config", mountPath = "/docker-config", readOnly = true },
            { name = "tmp", mountPath = "/tmp" },
          ]
          resources = {
            requests = { cpu = "200m", memory = "512Mi" }
            limits   = { cpu = "1", memory = "1Gi" }
          }
        },
      ]
      volumes = [
        { name = "buildkitd", emptyDir = {} },
        { name = "docker-config", emptyDir = { medium = "Memory", sizeLimit = "1Mi" } },
        { name = "tmp", emptyDir = {} },
        { name = "run-user", emptyDir = {} },
        { name = "local-tmp", emptyDir = {} },
      ]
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
    # 이미지 빌드용 파드 틀. Jenkinsfile에서 agent { label 'venfit-build' }로 쓴다(docs/ci-build.md).
    # 기본 에이전트 설정(서비스 계정 jenkins-push, 동시 1개)을 물려받는다. yamlTemplate은 통째로 바뀌므로 우선순위·노드 분리를 다시 적는다.
    additionalAgents = {
      venfit-build = {
        podName             = "venfit-build"
        customJenkinsLabels = ["venfit-build"]
        yamlTemplate        = yamlencode(local.jenkins_build_pod)
      }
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

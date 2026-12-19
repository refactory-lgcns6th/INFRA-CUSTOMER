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

  # Service를 만드는 차트는 ALB 컨트롤러 웹훅(mservice.elbv2.k8s.aws)이 준비된 뒤에 설치한다.
  # 먼저 시작하면 "no endpoints available for service aws-load-balancer-webhook-service"로 실패한다(12/19 사전 점검).
  # helm_release는 기본으로 파드가 준비될 때까지 기다리므로(wait) depends_on으로 충분하다.
  depends_on = [helm_release.alb_controller]
}

# ---------- ECK 오퍼레이터: Elasticsearch·Kibana를 만들고 관리한다 ----------
# Elasticsearch(3노드, 영역마다 1)와 Kibana CR은 venfit-deploy(observability 네임스페이스)에 있다.
# 오퍼레이터는 AWS 권한이 없다. 스냅샷 S3 권한은 ES 파드의 서비스 계정(irsa_es_snapshot)이 갖는다.
# 차트: elastic/eck-operator 3.6.0 (helm search repo elastic/eck-operator, 2026-12-19)
# 값: https://github.com/elastic/cloud-on-k8s/blob/v3.6.0/deploy/eck-operator/values.yaml
resource "helm_release" "eck_operator" {
  count            = var.install_k8s_addons ? 1 : 0
  name             = "eck-operator"
  namespace        = "elastic-system"
  create_namespace = true
  repository       = "https://helm.elastic.co"
  chart            = "eck-operator"
  version          = "3.6.0"

  values = [yamlencode({
    priorityClassName = "venfit-platform"
    resources = {
      requests = { cpu = "100m", memory = "150Mi" }
      limits   = { memory = "512Mi" }
    }
    # 관리할 네임스페이스를 observability 하나로 줄인다(다른 네임스페이스의 Elastic CR은 무시)
    managedNamespaces = [local.namespaces.observability]
    # Kibana에 보여 줄 사용 통계를 모으지 않는다
    telemetry = { disabled = true }
  })]

  depends_on = [kubernetes_priority_class_v1.this, helm_release.alb_controller] # ALB 웹훅이 준비된 뒤(external_secrets 주석)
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

  # 배포 알림(배포 계획서: 배포 성공·실패와 Degraded를 Slack으로). 알림 컨트롤러는 차트 기본으로 켜져 있다.
  # Slack 봇 토큰은 venfit-deploy가 Secrets Manager <name>/slack-deploy에서 Secret argocd-notifications-secret으로 가져온다
  # (그래서 차트는 Secret을 만들지 않는다). 수신 웹훅이 아니라 봇 토큰을 쓰는 이유: 웹훅 주소는 비밀 값으로 참조할 수 없어
  # 공개 레포에 주소가 남기 때문이다. 채널은 argocd_slack_channel, 비우면 구독을 만들지 않는다.
  # 트리거 조건은 공식 문서 예시를 따른다: https://argo-cd.readthedocs.io/en/stable/operator-manual/notifications/triggers/
  values = [yamlencode({
    notifications = {
      secret    = { create = false }
      notifiers = { "service.slack" = "token: $slack-token\n" }
      templates = {
        "template.app-deployed"        = "message: \":white_check_mark: {{.app.metadata.name}} 배포 완료 (커밋 {{.app.status.sync.revision}})\"\n"
        "template.app-sync-failed"     = "message: \":x: {{.app.metadata.name}} 동기화 실패: {{.app.status.operationState.message}}\"\n"
        "template.app-health-degraded" = "message: \":warning: {{.app.metadata.name}} 상태 Degraded (카나리·블루/그린이 멈췄거나 파드가 뜨지 않음)\"\n"
      }
      triggers = {
        "trigger.on-deployed"        = "- when: app.status.operationState.phase in ['Succeeded'] and app.status.health.status == 'Healthy'\n  oncePer: app.status.sync.revision\n  send: [app-deployed]\n"
        "trigger.on-sync-failed"     = "- when: app.status.operationState.phase in ['Error', 'Failed']\n  send: [app-sync-failed]\n"
        "trigger.on-health-degraded" = "- when: app.status.health.status == 'Degraded'\n  send: [app-health-degraded]\n"
      }
      subscriptions = var.argocd_slack_channel == "" ? [] : [{
        recipients = ["slack:${var.argocd_slack_channel}"]
        triggers   = ["on-deployed", "on-sync-failed", "on-health-degraded"]
      }]
    }
  })]

  set {
    name  = "server.service.type"
    value = "ClusterIP"
  }
  # 운영 도구 우선순위(platform.tf). 노드가 모자라면 업무 파드에 자리를 내준다
  set {
    name  = "global.priorityClassName"
    value = "venfit-platform"
  }

  depends_on = [kubernetes_priority_class_v1.this, helm_release.alb_controller] # ALB 웹훅이 준비된 뒤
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

# 빌드와 푸시를 다른 파드로 나눈다(배포 계획서 12/18판 Jenkins 파이프라인, docs/ci-build.md).
# 쿠버네티스는 AWS 권한(IRSA)을 파드 단위로만 주므로, 푸시 권한은 마지막 단계의 푸시 파드에만 둔다.
#   venfit-build: AWS 권한 없음(서비스 계정 토큰도 안 붙임). 테스트·Semgrep·Trivy(비밀정보·IaC)·빌드(이미지 파일)·
#                 취약점 검사·SBOM·차단 게이트. 이미지를 레지스트리에 올리지 않는다.
#     buildkit: BuildKit rootless(특권 없음). Kaniko(GoogleContainerTools)는 2025-06 보관되어 쓰지 않는다.
#               seccomp·AppArmor를 풀고 --oci-worker-no-process-sandbox로 돈다(공식 쿠버네티스 예시와 같다).
#     trivy   : 소스의 비밀정보·IaC, 이미지 파일의 취약점·SBOM(CycloneDX)
#     semgrep : 정적 분석
#   venfit-push : 서비스 계정 jenkins-push(IRSA: 벤핏 앱 ECR 푸시, S3 sbom 쓰기). 게이트를 통과한 이미지 파일만 받는다.
#     aws     : ECR 로그인 파일 만들기, SBOM을 다이제스트 이름으로 S3에
#     skopeo  : 이미지 파일을 ECR에 올리고 다이제스트를 파일로 남긴다(--digestfile)
# 출처: https://github.com/moby/buildkit/blob/v0.35.2/docs/rootless.md, examples/kubernetes/job.rootless.yaml
locals {
  jenkins_ci_images = {
    buildkit = "moby/buildkit:v0.35.2-rootless"          # https://hub.docker.com/r/moby/buildkit/tags (2026-12-10)
    trivy    = "aquasec/trivy:0.77.0"                    # CI security 작업과 같은 버전
    semgrep  = "semgrep/semgrep:1.190.0"                 # https://github.com/semgrep/semgrep/releases/tag/v1.190.0 (2026-12-17)
    aws      = "public.ecr.aws/aws-cli/aws-cli:2.44.2"   # 사전 점검 매니페스트와 같다
    skopeo   = "quay.io/skopeo/stable:v1.25.1-immutable" # https://quay.io/repository/skopeo/stable (바뀌지 않는 태그)
  }
  jenkins_ci_locked = {
    allowPrivilegeEscalation = false
    capabilities             = { drop = ["ALL"] }
    readOnlyRootFilesystem   = true
  }
  jenkins_ci_pod_security = {
    runAsNonRoot   = true
    runAsUser      = 1000
    runAsGroup     = 1000
    fsGroup        = 1000
    seccompProfile = { type = "RuntimeDefault" }
  }
  # 셸 하나로 대기하는 도구 컨테이너(Jenkins가 container('<이름>')으로 명령을 넣는다)
  jenkins_ci_tool = {
    for k, v in {
      trivy   = { req = { cpu = "200m", memory = "512Mi" }, lim = { cpu = "1", memory = "1Gi" }, env = [{ name = "TRIVY_CACHE_DIR", value = "/tmp/trivy" }] }
      semgrep = { req = { cpu = "200m", memory = "512Mi" }, lim = { cpu = "1", memory = "1536Mi" }, env = [{ name = "SEMGREP_SEND_METRICS", value = "off" }] }
      aws     = { req = { cpu = "50m", memory = "128Mi" }, lim = { cpu = "500m", memory = "256Mi" }, env = [] }
      skopeo  = { req = { cpu = "100m", memory = "128Mi" }, lim = { cpu = "1", memory = "512Mi" }, env = [] }
      } : k => {
      name            = k
      image           = local.jenkins_ci_images[k]
      command         = ["sleep"]
      args            = ["infinity"]
      env             = concat([{ name = "HOME", value = "/tmp" }, { name = "TMPDIR", value = "/tmp" }, { name = "DOCKER_CONFIG", value = "/docker-config" }], v.env)
      securityContext = local.jenkins_ci_locked
      volumeMounts    = [{ name = "tmp", mountPath = "/tmp" }, { name = "docker-config", mountPath = "/docker-config" }]
      resources       = { requests = v.req, limits = v.lim }
    }
  }
  jenkins_build_pod = {
    apiVersion = "v1"
    kind       = "Pod"
    spec = {
      priorityClassName            = "venfit-platform"
      affinity                     = local.jenkins_avoid_business
      automountServiceAccountToken = false
      securityContext              = local.jenkins_ci_pod_security
      containers = [
        {
          name  = "buildkit"
          image = local.jenkins_ci_images.buildkit
          args  = ["--oci-worker-no-process-sandbox"]
          # buildctl이 $HOME/.docker를 만들려다 읽기 전용 루트에서 실패한다(12/19 사전 점검). 빈 설정 폴더(docker-config)를 쓰게 한다
          env = [{ name = "DOCKER_CONFIG", value = "/docker-config" }]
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
        local.jenkins_ci_tool.trivy,
        local.jenkins_ci_tool.semgrep,
      ]
      volumes = [
        { name = "buildkitd", emptyDir = {} },
        { name = "run-user", emptyDir = {} },
        { name = "local-tmp", emptyDir = {} },
        { name = "tmp", emptyDir = {} },
        { name = "docker-config", emptyDir = { medium = "Memory", sizeLimit = "1Mi" } }, # 빈 채로 둔다(레지스트리 인증 없음)
      ]
    }
  }
  jenkins_push_pod = {
    apiVersion = "v1"
    kind       = "Pod"
    spec = {
      priorityClassName = "venfit-platform"
      affinity          = local.jenkins_avoid_business
      securityContext   = local.jenkins_ci_pod_security
      containers        = [local.jenkins_ci_tool.aws, local.jenkins_ci_tool.skopeo]
      volumes = [
        { name = "tmp", emptyDir = {} },
        { name = "docker-config", emptyDir = { medium = "Memory", sizeLimit = "1Mi" } },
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
      # 기본 에이전트와 빌드 파드는 푸시 권한(jenkins-push)을 갖지 않는다. 네임스페이스 기본 서비스 계정, 토큰 없음
      useDefaultServiceAccount = false
      yamlTemplate = yamlencode({
        spec = {
          priorityClassName            = "venfit-platform"
          affinity                     = local.jenkins_avoid_business
          automountServiceAccountToken = false
        }
      })
    }
    # Jenkinsfile에서 stage마다 agent { label 'venfit-build' } / agent { label 'venfit-push' }로 쓴다(docs/ci-build.md).
    # 기본 에이전트 설정(동시 1개)을 물려받는다. yamlTemplate은 통째로 바뀌므로 우선순위·노드 분리를 다시 적는다.
    additionalAgents = {
      venfit-build = {
        podName             = "venfit-build"
        customJenkinsLabels = ["venfit-build"]
        yamlTemplate        = yamlencode(local.jenkins_build_pod)
      }
      venfit-push = {
        podName             = "venfit-push"
        customJenkinsLabels = ["venfit-push"]
        serviceAccount      = "jenkins-push" # IRSA는 이 파드만
        yamlTemplate        = yamlencode(local.jenkins_push_pod)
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

  depends_on = [kubernetes_priority_class_v1.this, helm_release.alb_controller] # ALB 웹훅이 준비된 뒤
}

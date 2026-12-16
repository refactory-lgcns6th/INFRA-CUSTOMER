# 사내 벤핏 EKS: 웹(React), 백엔드(Spring Boot), 에이전트 서비스(LangGraph),
# 이벤트 처리기, 스케줄러, 미러링 작업, 관측(OTel·Phoenix)
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "20.37.2" # v20 마지막 버전. v21은 AWS provider 6.x가 필요하다

  cluster_name    = local.name
  tags            = { Component = "eks" }
  cluster_version = var.eks_version

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  cluster_endpoint_public_access       = true
  cluster_endpoint_public_access_cidrs = var.eks_public_endpoint_cidrs
  cluster_endpoint_private_access      = true

  # 제어부 로그(audit, api, authenticator)는 모듈 기본값대로 켜고, 보관은 다른 로그와 같게(기본 7일)
  cloudwatch_log_group_retention_in_days = var.log_retention_days
  cloudwatch_log_group_tags              = { Component = "eks" }

  # apply한 사람(IAM 사용자·역할)에게 클러스터 관리자 권한
  enable_cluster_creator_admin_permissions = true
  enable_irsa                              = true

  cluster_addons = {
    coredns    = {}
    kube-proxy = {}
    # 네트워크 정책(NetworkPolicy) 적용: 기본 거부, 온프레미스 대역은 ERP 어댑터만 (정책 자체는 앱 배포 설정)
    vpc-cni = {
      configuration_values = jsonencode({ enableNetworkPolicy = "true" })
    }
    eks-pod-identity-agent = {}
  }

  eks_managed_node_groups = {
    default = {
      # 1.33부터 AL2 AMI가 없다. AL2023을 명시한다
      ami_type       = "AL2023_x86_64_STANDARD"
      instance_types = var.node_instance_types
      capacity_type  = local.node_capacity_type
      min_size       = local.node_min
      desired_size   = local.node_desired
      max_size       = local.node_max
      disk_size      = 30
      tags           = { Component = "nodes" } # 노드 EC2·EBS에도 붙는다
    }
  }
}

# 노드 수와 구매 방식. 평소 Spot 3대(영역마다 1대), 시연 주간(demo_ha)에는 온디맨드 6대(영역마다 2대).
# 영역 하나가 멈춰도 남은 두 영역의 4대가 전부를 받는다.
# capacity_type이 바뀌면 노드 그룹이 새로 만들어진다(기존 노드를 지우고 교체).
locals {
  node_capacity_type = var.demo_ha ? "ON_DEMAND" : var.node_capacity_type
  node_min           = var.demo_ha ? 6 : var.node_min
  node_desired       = var.demo_ha ? 6 : var.node_desired
  node_max           = var.demo_ha ? 6 : var.node_max
}

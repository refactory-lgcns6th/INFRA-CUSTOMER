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
      capacity_type  = var.node_capacity_type
      min_size       = var.node_min
      desired_size   = var.node_desired
      max_size       = var.node_max
      # 프라이빗 서브넷 3개(a·b·c) 전부. ASG가 영역마다 고르게 나눠 띄운다
      subnet_ids = module.vpc.private_subnets
      disk_size  = 30
      tags       = { Component = "nodes" } # 노드 EC2·EBS에도 붙는다
      # 노드 교체(AMI 패치, 설정 변경) 때 한 번에 내려가는 비율. 6대면 2대씩. 모듈 기본값과 같지만 명시한다.
      # 패치 주기와 방법은 docs/node-patching.md
      update_config = { max_unavailable_percentage = 33 }
    }
  }
}

# 노드: 처음부터 6대(영역마다 2대). 영역 하나가 멈춰도 남은 두 영역의 4대가 전부를 받는다.
# 1/12~1/15는 Spot, 1/16~1/22는 온디맨드(node_capacity_type). 바꾸면 노드 그룹이 새로 만들어진다(기존 노드를 지우고 교체).
# 그래서 노드가 0대인 1/15(금) 18:00 이후에 바꿔 apply 한다(README "Spot → 온디맨드 전환").

# 사내 벤핏 VPC (고객사 사내망 흉내)
# - 프라이빗 서브넷: EKS 노드, 내부 ALB
# - 퍼블릭 서브넷: NAT 게이트웨이만
# - DB 서브넷: RDS
# - NAT는 영역마다 1개(3개, nat_per_az) + S3 게이트웨이 엔드포인트(무료)
# - 유료 인터페이스 엔드포인트는 두지 않는다. Bedrock·SQS 등은 NAT를 거친다.
# - 온프레미스(ERP·SSO)는 가상 프라이빗 게이트웨이 + Site-to-Site VPN (vpn.tf)
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.16"

  name = local.name
  cidr = var.vpc_cidr
  azs  = var.azs

  public_subnets   = [for i, _ in var.azs : cidrsubnet(var.vpc_cidr, 8, i)]
  private_subnets  = [for i, _ in var.azs : cidrsubnet(var.vpc_cidr, 4, i + 1)]
  database_subnets = [for i, _ in var.azs : cidrsubnet(var.vpc_cidr, 8, i + 100)]

  create_database_subnet_group = true

  # NAT는 영역마다 1개. 각 영역의 프라이빗 서브넷은 자기 영역 NAT로 나간다(영역 하나가 멈춰도 바깥 통신 유지).
  # NAT와 그 공인 IP(EIP)가 3개씩 생긴다(계정의 EIP 한도 확인). nat_per_az = false면 a에 1개만.
  enable_nat_gateway     = true
  single_nat_gateway     = !var.nat_per_az
  one_nat_gateway_per_az = var.nat_per_az

  enable_dns_hostnames = true
  enable_dns_support   = true

  # Site-to-Site VPN: 가상 프라이빗 게이트웨이를 붙이고 프라이빗 라우팅 테이블에 경로를 전파한다
  enable_vpn_gateway                 = var.enable_vpn
  propagate_private_route_tables_vgw = var.enable_vpn

  # VPC 흐름 로그 -> CloudWatch Logs (아키텍처 v2.0). 10분 단위로 모아 보내 양을 줄인다
  enable_flow_log                                 = var.enable_flow_logs
  create_flow_log_cloudwatch_log_group            = var.enable_flow_logs
  create_flow_log_cloudwatch_iam_role             = var.enable_flow_logs
  flow_log_traffic_type                           = "ALL"
  flow_log_max_aggregation_interval               = 600
  flow_log_cloudwatch_log_group_retention_in_days = var.log_retention_days
  vpc_flow_log_tags                               = { Component = "security" }

  # 비용 측정 태그 (VPC·서브넷 자체는 무료)
  nat_gateway_tags = { Component = "nat" }
  nat_eip_tags     = { Component = "nat" }
  vpn_gateway_tags = { Component = "vpn" }

  # ALB 컨트롤러가 서브넷을 찾는 표시
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = 1
  }
  public_subnet_tags = {
    "kubernetes.io/role/elb" = 1
  }
}

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = module.vpc.vpc_id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = module.vpc.private_route_table_ids
}

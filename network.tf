# 사내 벤핏 VPC (고객사 사내망 흉내)
# - 프라이빗 서브넷: EKS 노드, 내부 ALB
# - 퍼블릭 서브넷: NAT 게이트웨이만
# - DB 서브넷: RDS, ElastiCache
# - NAT 1개(단일 AZ, 비용) + S3 게이트웨이 엔드포인트(무료)
# - 유료 인터페이스 엔드포인트는 두지 않는다. Bedrock·SQS·SES 등은 NAT를 거친다.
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

  enable_nat_gateway     = true
  single_nat_gateway     = true
  one_nat_gateway_per_az = false

  enable_dns_hostnames = true
  enable_dns_support   = true

  # Site-to-Site VPN: 가상 프라이빗 게이트웨이를 붙이고 프라이빗 라우팅 테이블에 경로를 전파한다
  enable_vpn_gateway                 = var.enable_vpn
  propagate_private_route_tables_vgw = var.enable_vpn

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

# Site-to-Site VPN: 고객사 VPC <-> 온프레미스(ERP·회사 SSO)
# - 가상 프라이빗 게이트웨이는 vpc 모듈이 만든다(network.tf, enable_vpn_gateway)
# - 고객 게이트웨이 IP: customer_gateway_ip, 비어 있으면 시연 EC2의 EIP(demo_onprem.tf)
# - 정적 경로만 쓴다. 온프레미스 대역(onprem_cidr)을 경로로 등록한다
# - 사전 공유 키는 AWS가 만들고, Secrets Manager(<name>/vpn)에 터널 주소와 함께 넣는다.
#   이 키는 Terraform state에도 남는다(README).

locals {
  customer_gateway_ip = var.customer_gateway_ip != "" ? var.customer_gateway_ip : one(aws_eip.demo_onprem[*].public_ip)
}

resource "aws_customer_gateway" "this" {
  count      = var.enable_vpn ? 1 : 0
  bgp_asn    = 65000
  ip_address = local.customer_gateway_ip
  type       = "ipsec.1"

  tags = { Name = "${local.name}-cgw", Component = "vpn" }

  lifecycle {
    precondition {
      condition     = local.customer_gateway_ip != null
      error_message = "customer_gateway_ip를 넣거나 enable_demo_onprem = true로 둔다."
    }
  }
}

resource "aws_vpn_connection" "this" {
  count               = var.enable_vpn ? 1 : 0
  vpn_gateway_id      = module.vpc.vgw_id
  customer_gateway_id = aws_customer_gateway.this[0].id
  type                = "ipsec.1"
  static_routes_only  = true

  # 정책 기반 장비(strongSwan)와 맞추려고 양쪽 대역을 좁힌다
  local_ipv4_network_cidr  = var.onprem_cidr # 고객 게이트웨이(온프레미스) 쪽
  remote_ipv4_network_cidr = var.vpc_cidr    # AWS 쪽

  tags = { Name = "${local.name}-vpn", Component = "vpn" }
}

resource "aws_vpn_connection_route" "onprem" {
  count                  = var.enable_vpn ? 1 : 0
  destination_cidr_block = var.onprem_cidr
  vpn_connection_id      = aws_vpn_connection.this[0].id
}

# ---------- 터널 정보와 사전 공유 키 ----------
resource "aws_secretsmanager_secret" "vpn" {
  count       = var.enable_vpn ? 1 : 0
  tags        = { Component = "vpn" }
  name        = "${local.name}/vpn"
  description = "Site-to-Site VPN 터널 주소와 사전 공유 키 (state에도 남음)"
}

resource "aws_secretsmanager_secret_version" "vpn" {
  count     = var.enable_vpn ? 1 : 0
  secret_id = aws_secretsmanager_secret.vpn[0].id
  secret_string = jsonencode(merge(
    {
      tunnel1_address = aws_vpn_connection.this[0].tunnel1_address
      tunnel2_address = aws_vpn_connection.this[0].tunnel2_address
      tunnel1_psk     = aws_vpn_connection.this[0].tunnel1_preshared_key
      tunnel2_psk     = aws_vpn_connection.this[0].tunnel2_preshared_key
      aws_cidr        = var.vpc_cidr
      onprem_cidr     = var.onprem_cidr
      customer_ip     = local.customer_gateway_ip
    },
    # 시연용 Keycloak 관리자 비밀번호. 시연 EC2 역할은 이 비밀 하나만 읽으므로 여기에 같이 둔다
    var.enable_demo_onprem ? { keycloak_admin_password = random_password.keycloak_admin[0].result } : {},
  ))
}

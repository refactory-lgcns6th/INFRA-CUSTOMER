# 시연용 온프레미스 (enable_demo_onprem = true 일 때만)
# 현업처럼 ERP와 회사 SSO(Keycloak)는 AWS에 올리지 않고 팀원 노트북(=사내)에서 돌린다.
# 노트북은 고정 공인 IP가 없어 Site-to-Site VPN 장비로 바로 쓸 수 없으므로,
# 같은 계정의 별도 VPC에 EC2 1대를 "사내 VPN 장비" 역할로만 둔다.
#
#   EKS(ERP 어댑터) -> 가상 프라이빗 게이트웨이 -> Site-to-Site VPN -> 시연 EC2(strongSwan)
#                   -> WireGuard -> 노트북(ERP gateway, Keycloak)
#
# 노트북이 먼저 WireGuard 연결을 열므로 노트북 IP가 바뀌어도 된다.
# 고객사 VPC와는 VPN으로만 연결한다. VPC 피어링은 쓰지 않는다. SSH는 열지 않는다.

locals {
  # 노트북 WireGuard 대역: onprem_cidr 안의 /24 (기본 10.40.200.0/24). .1은 시연 EC2
  demo_wg_cidr    = cidrsubnet(var.onprem_cidr, 8, 200)
  demo_wg_port    = 51820
  demo_wg_address = cidrhost(local.demo_wg_cidr, 1)
  demo_wg_peers = [
    for i, key in var.demo_wg_peer_public_keys : { public_key = key, address = cidrhost(local.demo_wg_cidr, i + 2) }
  ]
}

resource "aws_vpc" "demo_onprem" {
  count                = var.enable_demo_onprem ? 1 : 0
  cidr_block           = var.onprem_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "${local.name}-demo-onprem", Component = "demo-onprem" }
}

resource "aws_internet_gateway" "demo_onprem" {
  count  = var.enable_demo_onprem ? 1 : 0
  vpc_id = aws_vpc.demo_onprem[0].id
  tags   = { Name = "${local.name}-demo-onprem", Component = "demo-onprem" }
}

resource "aws_subnet" "demo_onprem" {
  count             = var.enable_demo_onprem ? 1 : 0
  vpc_id            = aws_vpc.demo_onprem[0].id
  cidr_block        = cidrsubnet(var.onprem_cidr, 8, 0)
  availability_zone = var.azs[0]
  tags              = { Name = "${local.name}-demo-onprem-public", Component = "demo-onprem" }
}

resource "aws_route_table" "demo_onprem" {
  count  = var.enable_demo_onprem ? 1 : 0
  vpc_id = aws_vpc.demo_onprem[0].id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.demo_onprem[0].id
  }

  tags = { Name = "${local.name}-demo-onprem", Component = "demo-onprem" }
}

resource "aws_route_table_association" "demo_onprem" {
  count          = var.enable_demo_onprem ? 1 : 0
  subnet_id      = aws_subnet.demo_onprem[0].id
  route_table_id = aws_route_table.demo_onprem[0].id
}

# EIP를 먼저 만들고 고객 게이트웨이에 이 IP를 쓴다.
# 인스턴스에는 aws_eip_association으로 나중에 붙여 순환 참조를 피한다.
resource "aws_eip" "demo_onprem" {
  count  = var.enable_demo_onprem ? 1 : 0
  domain = "vpc"
  tags   = { Name = "${local.name}-demo-onprem", Component = "demo-onprem" }
}

# 시연 EC2가 첫 부팅 때 WireGuard 키를 만들고 공개 키만 여기에 적는다(개인 키는 EC2 밖으로 나가지 않는다).
# 노트북 설정할 때 이 값을 읽는다(README).
resource "aws_ssm_parameter" "demo_wg_public_key" {
  count       = var.enable_demo_onprem ? 1 : 0
  name        = "/${local.name}/demo-onprem/wireguard-public-key"
  description = "Demo on-prem EC2 WireGuard public key (written by the instance at first boot)"
  type        = "String"
  value       = "pending"
  tags        = { Component = "demo-onprem" }

  lifecycle {
    ignore_changes = [value]
  }
}

# ---------- 보안 그룹 ----------
resource "aws_security_group" "demo_onprem" {
  count       = var.enable_demo_onprem ? 1 : 0
  tags        = { Component = "demo-onprem" }
  name        = "${local.name}-demo-onprem"
  description = "Demo on-prem VPN appliance: IPsec from VPN tunnels, WireGuard from laptops"
  vpc_id      = aws_vpc.demo_onprem[0].id

  dynamic "ingress" {
    for_each = var.enable_vpn ? {
      ike  = { proto = "udp", port = 500 }
      natt = { proto = "udp", port = 4500 }
      esp  = { proto = "50", port = 0 }
    } : {}
    content {
      description = "IPsec ${ingress.key} from VPN tunnels"
      protocol    = ingress.value.proto
      from_port   = ingress.value.port
      to_port     = ingress.value.port
      cidr_blocks = [
        "${aws_vpn_connection.this[0].tunnel1_address}/32",
        "${aws_vpn_connection.this[0].tunnel2_address}/32",
      ]
    }
  }

  ingress {
    description = "WireGuard from laptops running ERP and Keycloak"
    protocol    = "udp"
    from_port   = local.demo_wg_port
    to_port     = local.demo_wg_port
    cidr_blocks = var.demo_wg_allowed_cidrs
  }

  egress {
    description = "Package install, Secrets Manager, SSM, IPsec, WireGuard"
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# ---------- 인스턴스 역할: <name>/vpn 읽기, WireGuard 공개 키 파라미터 쓰기만 ----------
data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "demo_onprem" {
  count              = var.enable_demo_onprem ? 1 : 0
  name               = "${local.name}-demo-onprem"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

data "aws_iam_policy_document" "demo_onprem" {
  count = var.enable_demo_onprem ? 1 : 0

  dynamic "statement" {
    for_each = var.enable_vpn ? [1] : []
    content {
      sid       = "ReadVpnSecret"
      actions   = ["secretsmanager:GetSecretValue"]
      resources = [aws_secretsmanager_secret.vpn[0].arn]
    }
  }

  statement {
    sid       = "WriteWireGuardPublicKey"
    actions   = ["ssm:PutParameter"]
    resources = [aws_ssm_parameter.demo_wg_public_key[0].arn]
  }
}

resource "aws_iam_role_policy" "demo_onprem" {
  count  = var.enable_demo_onprem ? 1 : 0
  name   = "vpn-appliance"
  role   = aws_iam_role.demo_onprem[0].id
  policy = data.aws_iam_policy_document.demo_onprem[0].json
}

resource "aws_iam_instance_profile" "demo_onprem" {
  count = var.enable_demo_onprem ? 1 : 0
  name  = "${local.name}-demo-onprem"
  role  = aws_iam_role.demo_onprem[0].name
}

# ---------- EC2 ----------
data "aws_ssm_parameter" "ubuntu_2404" {
  count = var.enable_demo_onprem ? 1 : 0
  name  = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

resource "aws_instance" "demo_onprem" {
  count                  = var.enable_demo_onprem ? 1 : 0
  ami                    = data.aws_ssm_parameter.ubuntu_2404[0].value
  instance_type          = var.demo_onprem_instance_type
  subnet_id              = aws_subnet.demo_onprem[0].id
  vpc_security_group_ids = [aws_security_group.demo_onprem[0].id]
  iam_instance_profile   = aws_iam_instance_profile.demo_onprem[0].name

  root_block_device {
    volume_size = 10
    volume_type = "gp3"
    encrypted   = true
    tags        = { Component = "demo-onprem" }
  }

  metadata_options {
    http_tokens = "required"
  }

  user_data = templatefile("${path.module}/templates/demo_onprem_user_data.sh.tftpl", {
    region           = var.region
    vpn_secret_id    = var.enable_vpn ? aws_secretsmanager_secret.vpn[0].arn : ""
    wg_param_name    = aws_ssm_parameter.demo_wg_public_key[0].name
    wg_address       = local.demo_wg_address
    wg_prefix_length = split("/", local.demo_wg_cidr)[1]
    wg_port          = local.demo_wg_port
    wg_peers         = local.demo_wg_peers
  })
  # 노트북 공개 키 목록을 바꾸면 인스턴스가 새로 만들어지고 EC2 WireGuard 키도 바뀐다(README)
  user_data_replace_on_change = true

  # 시작할 때 터널 정보를 읽고 공개 키를 쓰므로 비밀 값과 권한이 먼저 있어야 한다
  depends_on = [aws_secretsmanager_secret_version.vpn, aws_iam_role_policy.demo_onprem]

  lifecycle {
    # AMI 파라미터가 새 이미지를 가리켜도 인스턴스를 바꾸지 않는다
    ignore_changes = [ami]
  }

  tags = { Name = "${local.name}-demo-onprem", Component = "demo-onprem" }
}

resource "aws_eip_association" "demo_onprem" {
  count         = var.enable_demo_onprem ? 1 : 0
  allocation_id = aws_eip.demo_onprem[0].id
  instance_id   = aws_instance.demo_onprem[0].id
}

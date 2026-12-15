# 시연용 온프레미스 (enable_demo_onprem = true 일 때만)
# 같은 계정에 VPC를 따로 만들고, EC2 1대에 VPN 장비(strongSwan), 시연용 ERP, Keycloak을 올린다.
# 고객사 VPC와는 Site-to-Site VPN(vpn.tf)으로만 연결한다. VPC 피어링은 쓰지 않는다.
# SSH는 열지 않는다.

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

resource "random_password" "keycloak_admin" {
  count   = var.enable_demo_onprem ? 1 : 0
  length  = 24
  special = false
}

# ---------- 보안 그룹 ----------
resource "aws_security_group" "demo_onprem" {
  count       = var.enable_demo_onprem ? 1 : 0
  tags        = { Component = "demo-onprem" }
  name        = "${local.name}-demo-onprem"
  description = "Demo on-prem: IPsec from VPN tunnels, ERP and Keycloak from customer VPC only"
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
    description = "Demo ERP API from customer VPC"
    protocol    = "tcp"
    from_port   = var.demo_erp_port
    to_port     = var.demo_erp_port
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    description = "Keycloak from customer VPC"
    protocol    = "tcp"
    from_port   = var.keycloak_port
    to_port     = var.keycloak_port
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    description = "Package install, image pull, Secrets Manager, IPsec"
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# ---------- 인스턴스 역할: <name>/vpn 읽기만 ----------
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

resource "aws_iam_role_policy" "demo_onprem" {
  count = var.enable_demo_onprem && var.enable_vpn ? 1 : 0
  name  = "read-vpn-secret"
  role  = aws_iam_role.demo_onprem[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "secretsmanager:GetSecretValue"
      Resource = aws_secretsmanager_secret.vpn[0].arn
    }]
  })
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
  instance_type          = "t3.medium"
  subnet_id              = aws_subnet.demo_onprem[0].id
  vpc_security_group_ids = [aws_security_group.demo_onprem[0].id]
  iam_instance_profile   = aws_iam_instance_profile.demo_onprem[0].name

  root_block_device {
    volume_size = 30
    volume_type = "gp3"
    encrypted   = true
    tags        = { Component = "demo-onprem" }
  }

  metadata_options {
    http_tokens = "required"
  }

  user_data = templatefile("${path.module}/templates/demo_onprem_user_data.sh.tftpl", {
    region         = var.region
    vpn_secret_id  = var.enable_vpn ? aws_secretsmanager_secret.vpn[0].arn : ""
    erp_image      = var.demo_erp_image
    erp_port       = var.demo_erp_port
    keycloak_image = var.keycloak_image
    keycloak_port  = var.keycloak_port
  })
  user_data_replace_on_change = true

  # 시작할 때 터널 정보를 읽으므로 비밀 값이 먼저 있어야 한다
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

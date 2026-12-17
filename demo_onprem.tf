# 시연용 온프레미스 (enable_demo_onprem = true 일 때만), 클라우드 아키텍처 v2.2
# 같은 계정에 VPC를 따로 만들고, EC2 1대가 고객사 전산실 역할을 한다.
#   - strongSwan: 회사 VPN 장비 (EIP = 회사의 고정 공인 IP)
#   - 가상 고객사 도담·VDF의 ERP 2종 (docker compose). 벤핏 하나가 ERP 연동 설정만 바꿔 차례로 시험한다
#   - Keycloak: 회사 SSO
#   - 메일 서버(Mailpit): 회사 메일. 견적 메일은 ERP 어댑터가 VPN 너머 이 서버로 보낸다
#
#   EKS(ERP 어댑터) -> 가상 프라이빗 게이트웨이 -> Site-to-Site VPN -> 시연 EC2(ERP API, Keycloak, 메일)
#   팀원 노트북 -> SSM 포트 포워딩 -> 시연 EC2 -> VPN -> 내부 ALB / Keycloak
#
# 고객사 VPC와는 VPN으로만 연결한다. VPC 피어링은 쓰지 않는다. SSH는 열지 않는다(SSM으로 접속).
# EC2에서 strongSwan을 내리면 ERP 호출이 바로 막힌다("고객사가 VPN을 끊으면 차단" 장면).

locals {
  demo_mail_ports = { smtp = 1025, api = 8025 } # Mailpit 기본 포트(SMTP, 웹 화면·API)

  # 이미지가 정해진 회사와, venfit-mock-erp에서 빌드할 회사
  demo_erp_image_companies = { for k, img in var.demo_erp_images : k => { image = img, port = var.demo_erp_ports[k] } if img != "" }
  demo_erp_build_companies = sort([for k, img in var.demo_erp_images : k if img == ""])

  # 벤핏 VPC에서만 여는 포트
  demo_service_ports = merge(
    { for k in keys(var.demo_erp_images) : "${k} ERP API" => var.demo_erp_ports[k] },
    { "Keycloak" = var.keycloak_port, "Mail SMTP" = local.demo_mail_ports.smtp, "Mail API" = local.demo_mail_ports.api },
  )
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

# ---------- 시연용 비밀 값: Keycloak 관리자 비밀번호, ERP API 키 ----------
# 시연 전용 값이라 Terraform이 만든다(state에도 남는다). 출력에는 넣지 않는다.
# BE의 ERP 어댑터는 이 값을 <name>/erp 비밀 값에 옮겨 적어 쓴다(README).
resource "random_password" "demo_onprem" {
  for_each = var.enable_demo_onprem ? toset(["keycloak_admin_password", "vdf_api_key", "dodam_api_token"]) : toset([])
  length   = 32
  special  = false
}

resource "aws_secretsmanager_secret" "demo_onprem" {
  count                   = var.enable_demo_onprem ? 1 : 0
  tags                    = { Component = "demo-onprem" }
  name                    = "${local.name}/demo-onprem"
  recovery_window_in_days = var.secret_recovery_window_days
  description             = "Demo on-prem: Keycloak admin password, demo ERP API keys"
}

resource "aws_secretsmanager_secret_version" "demo_onprem" {
  count         = var.enable_demo_onprem ? 1 : 0
  secret_id     = aws_secretsmanager_secret.demo_onprem[0].id
  secret_string = jsonencode({ for k, v in random_password.demo_onprem : k => v.result })
}

# ---------- 보안 그룹 ----------
resource "aws_security_group" "demo_onprem" {
  count       = var.enable_demo_onprem ? 1 : 0
  tags        = { Component = "demo-onprem" }
  name        = "${local.name}-demo-onprem"
  description = "Demo on-prem: IPsec from VPN tunnels, ERP API, Keycloak, mail from customer VPC only"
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

  # ERP API, Keycloak, 메일 서버는 벤핏 VPC 대역(VPN을 거친 요청)에서만 받는다
  dynamic "ingress" {
    for_each = local.demo_service_ports
    content {
      description = "${ingress.key} from customer VPC"
      protocol    = "tcp"
      from_port   = ingress.value
      to_port     = ingress.value
      cidr_blocks = [var.vpc_cidr]
    }
  }

  egress {
    description = "Package and image install, GitHub, Secrets Manager, SSM, IPsec"
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# ---------- 인스턴스 역할: SSM 접속, 비밀 값 2개 읽기만 ----------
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

# 팀원 SSM 포트 포워딩(Session Manager)용 AWS 관리형 정책
resource "aws_iam_role_policy_attachment" "demo_onprem_ssm" {
  count      = var.enable_demo_onprem ? 1 : 0
  role       = aws_iam_role.demo_onprem[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "demo_onprem" {
  count = var.enable_demo_onprem ? 1 : 0

  statement {
    sid       = "ReadSecrets"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = concat([aws_secretsmanager_secret.demo_onprem[0].arn], aws_secretsmanager_secret.vpn[*].arn)
  }
}

resource "aws_iam_role_policy" "demo_onprem" {
  count  = var.enable_demo_onprem ? 1 : 0
  name   = "read-demo-secrets"
  role   = aws_iam_role.demo_onprem[0].id
  policy = data.aws_iam_policy_document.demo_onprem[0].json
}

resource "aws_iam_instance_profile" "demo_onprem" {
  count = var.enable_demo_onprem ? 1 : 0
  name  = "${local.name}-demo-onprem"
  role  = aws_iam_role.demo_onprem[0].name
}

# ---------- EC2 ----------
# Canonical Ubuntu AMI에는 SSM 에이전트(snap)가 들어 있다
data "aws_ssm_parameter" "ubuntu_2404" {
  count = var.enable_demo_onprem ? 1 : 0
  name  = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

resource "aws_instance" "demo_onprem" {
  count                  = var.enable_demo_onprem ? 1 : 0
  ami                    = data.aws_ssm_parameter.ubuntu_2404[0].value
  instance_type          = var.demo_instance_type
  subnet_id              = aws_subnet.demo_onprem[0].id
  vpc_security_group_ids = [aws_security_group.demo_onprem[0].id]
  iam_instance_profile   = aws_iam_instance_profile.demo_onprem[0].name

  root_block_device {
    volume_size = 40
    volume_type = "gp3"
    encrypted   = true
    tags        = { Component = "demo-onprem" }
  }

  metadata_options {
    http_tokens = "required"
  }

  user_data = templatefile("${path.module}/templates/demo_onprem_user_data.sh.tftpl", {
    region              = var.region
    vpn_secret_id       = var.enable_vpn ? aws_secretsmanager_secret.vpn[0].arn : ""
    demo_secret_id      = aws_secretsmanager_secret.demo_onprem[0].arn
    erp_repo_url        = var.demo_erp_repo_url
    erp_git_ref         = var.demo_erp_git_ref
    erp_seed            = var.demo_erp_seed_data ? "1" : "0"
    erp_build_companies = local.demo_erp_build_companies
    erp_image_companies = local.demo_erp_image_companies
    keycloak_image      = var.keycloak_image
    keycloak_port       = var.keycloak_port
    mail_server_image   = var.mail_server_image
    mail_smtp_port      = local.demo_mail_ports.smtp
    mail_api_port       = local.demo_mail_ports.api
    aws_cidr            = var.vpc_cidr
    mss_clamp_bytes     = 1300
  })
  # ERP 버전·이미지, Keycloak·메일 서버 이미지를 바꾸면 인스턴스를 새로 만든다
  user_data_replace_on_change = true

  # 시작할 때 비밀 값을 읽으므로 값과 권한이 먼저 있어야 한다
  depends_on = [
    aws_secretsmanager_secret_version.vpn,
    aws_secretsmanager_secret_version.demo_onprem,
    aws_iam_role_policy.demo_onprem,
    aws_iam_role_policy_attachment.demo_onprem_ssm,
  ]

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

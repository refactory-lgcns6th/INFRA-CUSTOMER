output "cluster_name" {
  value = module.eks.cluster_name
}

output "kubeconfig_command" {
  value = "aws eks update-kubeconfig --name ${module.eks.cluster_name} --region ${var.region}"
}

output "db_endpoint" {
  value = aws_db_instance.this.address
}

output "db_master_secret_arn" {
  value = aws_db_instance.this.master_user_secret[0].secret_arn
}

output "ecr_urls" {
  description = "앱 CI가 이미지를 올릴 곳"
  value       = { for k, r in aws_ecr_repository.app : k => r.repository_url }
}

output "irsa_role_arns" {
  description = "앱 서비스 계정에 붙일 역할 (eks.amazonaws.com/role-arn)"
  value = {
    agent        = module.irsa_agent.iam_role_arn
    backend      = module.irsa_backend.iam_role_arn
    mirror       = module.irsa_mirror.iam_role_arn
    jenkins_push = module.irsa_jenkins_push.iam_role_arn
  }
}

output "pr_events_queue_url" {
  value = aws_sqs_queue.pr_events.url
}

output "documents_bucket" {
  value = aws_s3_bucket.this["documents"].bucket
}

output "vpn_tunnel_addresses" {
  description = "AWS 쪽 VPN 터널 바깥 주소 2개 (공개 IP, 민감하지 않음)"
  value       = var.enable_vpn ? [aws_vpn_connection.this[0].tunnel1_address, aws_vpn_connection.this[0].tunnel2_address] : []
}

output "demo_onprem_public_ip" {
  description = "시연 EC2의 EIP (고객 게이트웨이 IP)"
  value       = one(aws_eip.demo_onprem[*].public_ip)
}

output "demo_wg_endpoint" {
  description = "노트북 WireGuard 설정의 Endpoint (시연 EC2 EIP:51820)"
  value       = var.enable_demo_onprem ? "${aws_eip.demo_onprem[0].public_ip}:${local.demo_wg_port}" : null
}

output "demo_wg_public_key_parameter" {
  description = "시연 EC2 WireGuard 공개 키가 들어 있는 SSM 파라미터 이름 (첫 부팅 뒤 채워짐)"
  value       = one(aws_ssm_parameter.demo_wg_public_key[*].name)
}

output "demo_wg_laptop_addresses" {
  description = "노트북별 WireGuard 주소 (demo_wg_peer_public_keys 순서). BE의 ERP 주소에 쓴다"
  value       = [for p in local.demo_wg_peers : p.address]
}

output "onprem_cidr" {
  value = var.onprem_cidr
}

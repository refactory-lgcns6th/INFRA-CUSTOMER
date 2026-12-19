output "cluster_name" {
  value = module.eks.cluster_name
}

output "kubeconfig_command" {
  value = "aws eks update-kubeconfig --name ${module.eks.cluster_name} --region ${var.region}"
}

output "db_endpoint" {
  description = "Aurora writer 주소(쓰기·트랜잭션). 승격되면 새 writer를 가리킨다"
  value       = aws_rds_cluster.this.endpoint
}

output "db_reader_endpoint" {
  description = "Aurora reader 주소(읽기 전용 조회). reader가 없으면 writer로 간다"
  value       = aws_rds_cluster.this.reader_endpoint
}

output "db_endpoints_secret_arn" {
  description = "writer·reader 주소 비밀 값(JSON host_writer, host_reader, port, dbname)"
  value       = aws_secretsmanager_secret.db_endpoints.arn
}

output "db_master_secret_arn" {
  value = aws_rds_cluster.this.master_user_secret[0].secret_arn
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
    es_snapshot  = module.irsa_es_snapshot.iam_role_arn
    grafana      = module.irsa_grafana.iam_role_arn
  }
}

output "secret_reader_role_arns" {
  description = "네임스페이스별 secret-reader 서비스 계정 역할 (SecretStore auth.jwt.serviceAccountRef)"
  value       = { for k, m in module.irsa_secret_reader : local.secret_reader_namespaces[k] => m.iam_role_arn }
}

output "namespaces" {
  description = "앱 네임스페이스 (아키텍처 v2.0)"
  value       = local.namespaces
}

output "s3_buckets" {
  description = "앱 버킷 이름"
  value       = { for k, b in aws_s3_bucket.this : k => b.bucket }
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

output "demo_onprem_instance_id" {
  description = "시연 EC2 인스턴스 ID (SSM 포트 포워딩의 --target)"
  value       = one(aws_instance.demo_onprem[*].id)
}

output "demo_onprem_private_ip" {
  description = "시연 EC2 사설 IP. BE ERP 어댑터 주소(http://<IP>:8101/api, :8201/erp)와 Keycloak 주소(:8080)에 쓴다"
  value       = one(aws_instance.demo_onprem[*].private_ip)
}

output "demo_onprem_endpoints" {
  description = "벤핏(ERP 어댑터)이 VPN 너머로 부를 시연 온프레미스 주소. 도담과 VDF는 ERP 연동 설정만 바꿔 차례로 쓴다"
  value = var.enable_demo_onprem ? {
    dodam_erp = "http://${aws_instance.demo_onprem[0].private_ip}:${var.demo_erp_ports["dodam"]}"
    vdf_erp   = "http://${aws_instance.demo_onprem[0].private_ip}:${var.demo_erp_ports["vdf"]}"
    keycloak  = "http://${aws_instance.demo_onprem[0].private_ip}:${var.keycloak_port}"
    mail_smtp = "${aws_instance.demo_onprem[0].private_ip}:${local.demo_mail_ports.smtp}"
    mail_api  = "http://${aws_instance.demo_onprem[0].private_ip}:${local.demo_mail_ports.api}"
  } : null
}

output "demo_onprem_secret_name" {
  description = "시연 Keycloak 관리자 비밀번호·ERP API 키가 든 비밀 값 이름 (값은 출력하지 않는다)"
  value       = one(aws_secretsmanager_secret.demo_onprem[*].name)
}

output "onprem_cidr" {
  value = var.onprem_cidr
}

output "bedrock_app_profile_arns" {
  description = "모델별 애플리케이션 추론 프로필 ARN. 에이전트 앱이 modelId로 쓴다(비용이 모델별로 나뉜다)"
  value       = { for id, p in aws_bedrock_inference_profile.app : id => p.arn }
}

output "ha_status" {
  description = "3개 영역 이중화 상태: NAT 개수(3), Aurora 인스턴스 영역, 노드 구매 방식·수(근무시간 6), 노드 서브넷(영역마다 1개)"
  value = {
    nat_gateway_count  = length(module.vpc.natgw_ids)
    db_instance_azs    = concat([aws_rds_cluster_instance.writer.availability_zone], aws_rds_cluster_instance.reader[*].availability_zone)
    node_capacity_type = var.node_capacity_type
    node_desired       = var.node_desired
    node_subnet_ids    = module.vpc.private_subnets
  }
}

# ---------- 사전 점검 스크립트(scripts/precheck)가 읽는 값 ----------
output "vpn_connection_id" {
  value = one(aws_vpn_connection.this[*].id)
}

output "node_asg_name" {
  description = "노드 그룹 ASG 이름(스케줄 수동 시험, 노드 수 조정)"
  value       = local.node_asg_name
}

output "db_cluster_identifier" {
  description = "Aurora 클러스터 이름(스케줄 수동 시험, 장애 전환 시험)"
  value       = aws_rds_cluster.this.cluster_identifier
}

output "cloudtrail_arn" {
  description = "권한 목록 뽑기(IAM Access Analyzer 정책 생성)에 쓰는 트레일"
  value       = one(aws_cloudtrail.this[*].arn)
}

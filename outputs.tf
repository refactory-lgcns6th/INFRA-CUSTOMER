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
    agent   = module.irsa_agent.iam_role_arn
    backend = module.irsa_backend.iam_role_arn
    mirror  = module.irsa_mirror.iam_role_arn
  }
}

output "pr_events_queue_url" {
  value = aws_sqs_queue.pr_events.url
}

output "documents_bucket" {
  value = aws_s3_bucket.this["documents"].bucket
}

output "cognito_user_pool_id" {
  value = aws_cognito_user_pool.this.id
}

output "cognito_web_client_id" {
  value = aws_cognito_user_pool_client.web.id
}

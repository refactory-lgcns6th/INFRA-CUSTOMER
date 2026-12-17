# 사내 DB: 같은 14개 논리 테이블(중앙 미러, CENTRAL 행은 읽기 전용)
#        + 거래 7개 표 + 업무 모듈 + 대화·메일·법령 벡터
# pgvector는 RDS PostgreSQL 기본 제공. 앱 마이그레이션에서 CREATE EXTENSION vector; 로 켠다.
resource "aws_security_group" "db" {
  tags        = { Component = "rds" }
  name        = "${local.name}-db"
  description = "Customer PostgreSQL: only from EKS nodes"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description     = "PostgreSQL from EKS nodes"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [module.eks.node_security_group_id]
  }
}

resource "aws_db_instance" "this" {
  tags       = { Component = "rds" }
  identifier = "${local.name}-db"

  engine         = "postgres"
  engine_version = var.db_engine_version
  instance_class = var.db_instance_class

  allocated_storage     = var.db_allocated_storage
  max_allocated_storage = var.db_allocated_storage * 5
  storage_type          = "gp3"
  storage_encrypted     = true

  db_name                     = "venfit"
  username                    = "venfit_admin"
  manage_master_user_password = true

  db_subnet_group_name   = module.vpc.database_subnet_group_name
  vpc_security_group_ids = [aws_security_group.db.id]
  publicly_accessible    = false
  # Multi-AZ: 다른 가용 영역에 대기 DB를 두고 장애 때 자동으로 넘긴다(rds_multi_az, 기본 true).
  # Multi-AZ 인스턴스도 중지·시작할 수 있다(평일 스케줄, schedule.tf). 단 중지된 RDS의 설정은 바꿀 수 없다
  multi_az = var.rds_multi_az
  # 설정 변경을 다음 유지 관리 시간까지 미루지 않는다. RDS가 켜져 있을 때(근무시간) apply 한다
  apply_immediately = true

  backup_retention_period = 7
  deletion_protection     = var.db_deletion_protection

  # 사전 점검은 마지막 스냅샷을 남기지 않는다(같은 날 다시 만들면 이름이 겹치고, 남으면 요금이 나간다)
  skip_final_snapshot       = var.db_skip_final_snapshot
  final_snapshot_identifier = "${local.name}-db-final"
  copy_tags_to_snapshot     = true

  auto_minor_version_upgrade   = true
  performance_insights_enabled = false
}

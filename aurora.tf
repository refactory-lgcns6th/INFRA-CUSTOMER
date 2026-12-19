# 사내 DB: Aurora PostgreSQL 3개(결정 2026-12-19, 작업 지시 v7 PR 10). RDS Multi-AZ를 대신한다.
#   writer(a) 하나 + reader(b, c). 쓰기는 writer 주소, 읽기 전용 조회는 reader 주소로 나눈다.
#   writer가 죽으면 reader가 승격한다(보통 30초 안팎). 저장소는 3개 영역에 자동 복제되고 요금은 한 벌만 낸다.
# 테이블: 같은 14개 논리 테이블(중앙 미러, CENTRAL 행은 읽기 전용) + 거래 7개 표 + 업무 모듈 + 대화·메일·법령 벡터 + Phoenix
# pgvector는 Aurora PostgreSQL 기본 제공. 앱 마이그레이션에서 CREATE EXTENSION vector; 로 켠다.
# 출처: https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/Concepts.AuroraHighAvailability.html
#       https://docs.aws.amazon.com/AmazonRDS/latest/AuroraPostgreSQLReleaseNotes/AuroraPostgreSQL.Extensions.html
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

resource "aws_rds_cluster" "this" {
  tags               = { Component = "rds" }
  cluster_identifier = "${local.name}-db"

  engine         = "aurora-postgresql"
  engine_mode    = "provisioned"
  engine_version = var.db_engine_version

  database_name               = "venfit"
  master_username             = "venfit_admin"
  manage_master_user_password = true # 비밀번호는 RDS가 Secrets Manager에 만든다(db_master_secret_arn)

  db_subnet_group_name   = module.vpc.database_subnet_group_name
  vpc_security_group_ids = [aws_security_group.db.id]
  storage_encrypted      = true

  backup_retention_period = 7
  preferred_backup_window = "16:00-17:00" # UTC = KST 01:00~02:00. 클러스터가 꺼져 있으면 자동 백업은 건너뛴다(AWS Backup은 평일 12:00, security.tf)
  copy_tags_to_snapshot   = true
  deletion_protection     = var.db_deletion_protection

  # 사전 점검은 마지막 스냅샷을 남기지 않는다(같은 날 다시 만들면 이름이 겹치고, 남으면 요금이 나간다)
  skip_final_snapshot       = var.db_skip_final_snapshot
  final_snapshot_identifier = "${local.name}-db-final"

  # 설정 변경을 다음 유지 관리 시간까지 미루지 않는다. 클러스터가 켜져 있을 때(근무시간) apply 한다
  apply_immediately = true
}

# writer: 첫 영역(a). 클러스터의 첫 인스턴스가 writer가 되므로 reader보다 먼저 만든다
resource "aws_rds_cluster_instance" "writer" {
  tags               = { Component = "rds" }
  identifier         = "${local.name}-db-1"
  cluster_identifier = aws_rds_cluster.this.id
  engine             = aws_rds_cluster.this.engine
  engine_version     = aws_rds_cluster.this.engine_version
  instance_class     = var.db_instance_class
  availability_zone  = var.azs[0]
  promotion_tier     = 0

  db_subnet_group_name         = module.vpc.database_subnet_group_name
  publicly_accessible          = false
  auto_minor_version_upgrade   = false # 버전은 db_engine_version으로만 바꾼다(state와 어긋나지 않게)
  performance_insights_enabled = false
  apply_immediately            = true
}

# reader: 나머지 영역(b, c)에 하나씩. 승격 순서는 promotion_tier(작을수록 먼저): b가 1, c가 2
resource "aws_rds_cluster_instance" "reader" {
  count              = var.db_reader_count
  tags               = { Component = "rds" }
  identifier         = "${local.name}-db-${count.index + 2}"
  cluster_identifier = aws_rds_cluster.this.id
  engine             = aws_rds_cluster.this.engine
  engine_version     = aws_rds_cluster.this.engine_version
  instance_class     = var.db_instance_class
  availability_zone  = var.azs[(count.index + 1) % length(var.azs)]
  promotion_tier     = count.index + 1

  db_subnet_group_name         = module.vpc.database_subnet_group_name
  publicly_accessible          = false
  auto_minor_version_upgrade   = false
  performance_insights_enabled = false
  apply_immediately            = true

  depends_on = [aws_rds_cluster_instance.writer]
}

# 앱이 읽는 DB 주소. 비밀번호는 RDS가 관리하는 비밀 값(db_master_secret_arn)에 따로 있다.
#   host_writer : 쓰기·트랜잭션 (클러스터 주소, 승격되면 새 writer를 가리킨다)
#   host_reader : 읽기 전용 조회 (reader 주소, reader 여러 개에 나눠 보낸다)
resource "aws_secretsmanager_secret" "db_endpoints" {
  tags                    = { Component = "rds" }
  name                    = "${local.name}/db-endpoints"
  recovery_window_in_days = var.secret_recovery_window_days
  description             = "Aurora writer·reader 주소(JSON: host_writer, host_reader, port, dbname)"
}

resource "aws_secretsmanager_secret_version" "db_endpoints" {
  secret_id = aws_secretsmanager_secret.db_endpoints.id
  secret_string = jsonencode({
    host_writer = aws_rds_cluster.this.endpoint
    host_reader = aws_rds_cluster.this.reader_endpoint
    port        = tostring(aws_rds_cluster.this.port)
    dbname      = aws_rds_cluster.this.database_name
  })
}

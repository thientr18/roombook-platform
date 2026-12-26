# PostgreSQL 18 on RDS, Multi-AZ: a standby in the other zone receives every write before it is
# confirmed, and when the primary, its storage or its zone fails, RDS promotes the standby in
# one to two minutes under the same endpoint. No booking that was confirmed is lost.
#
# Staging and production are separate databases on this instance, each with its own role that
# cannot connect to the other one. Both are created once with the admin role and travel in every
# snapshot from then on.
#
# Every session: make cloud-down deletes the instance with a final snapshot, and make cloud-up
# creates it from the newest one (scripts/cloud-up.sh passes var.restore_snapshot).

resource "aws_db_subnet_group" "main" {
  name        = var.project
  description = "RoomBook PostgreSQL: the private subnets of both zones"
  subnet_ids  = [for s in aws_subnet.private : s.id]
}

resource "aws_db_parameter_group" "postgres" {
  name_prefix = "${var.project}-postgres18-"
  description = "RoomBook PostgreSQL 18"
  family      = "postgres18"

  # No unencrypted connection, even from inside the VPC. The app checks the server's certificate
  # against the RDS CA bundle (DATABASE_SSL_CA). PostgreSQL 15 and later have 1 by default, and RDS
  # does not store another apply method for a value that stays the same: with "immediate", every
  # plan would want to change it again.
  parameter {
    name         = "rds.force_ssl"
    value        = "1"
    apply_method = "pending-reboot"
  }

  # Log any statement that alone takes the whole latency objective (300 ms).
  parameter {
    name  = "log_min_duration_statement"
    value = "300"
  }

  lifecycle {
    create_before_destroy = true
  }
}

# Every instance gets its own final snapshot name, so a session never collides with an older one.
resource "random_id" "final_snapshot" {
  byte_length = 4
}

# trivy:ignore:AVD-AWS-0177 No deletion protection: make cloud-down deletes this instance every session on purpose, and the final snapshot is what protects the data.
# trivy:ignore:AVD-AWS-0176 No IAM database authentication: the app signs in with a password per environment (DATABASE_URL), and IAM tokens would need app code, which is frozen.
# trivy:ignore:AVD-AWS-0133 No Performance Insights: slow statements are logged (log_min_duration_statement) and the database is watched from Grafana Cloud with the rest of RoomBook.
resource "aws_db_instance" "main" {
  identifier = var.project
  engine     = "postgres"
  # A restore keeps the snapshot's 18.x: the provider would send "18" to ModifyDBInstance right
  # after it, as an upgrade to the version the instance already runs, which RDS can reject.
  # Minor versions come from auto_minor_version_upgrade either way.
  engine_version = var.restore_snapshot == "" ? "18" : null
  instance_class = var.db_instance_class
  multi_az       = true

  # The newest final snapshot, when there is one: storage, roles and databases come from it.
  snapshot_identifier = var.restore_snapshot == "" ? null : var.restore_snapshot
  username            = "roombook_admin"

  # RDS keeps the admin password in Secrets Manager and rotates it; it is never in Terraform, a
  # file or a pipeline. The app's own roles have their own passwords (foundation/parameters.tf).
  manage_master_user_password = true

  storage_type          = "gp3"
  allocated_storage     = var.db_storage_gb
  max_allocated_storage = var.db_storage_gb * 5
  storage_encrypted     = true # with the AWS managed key; the snapshots are encrypted too

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.database.id]
  parameter_group_name   = aws_db_parameter_group.postgres.name
  publicly_accessible    = false
  port                   = 5432

  # Automated backups and point-in-time restore to any second of the instance's life, up to 7 days.
  backup_retention_period = 7
  backup_window           = "18:00-18:30"         # 01:00 in Vietnam
  maintenance_window      = "sun:19:00-sun:20:00" # Monday 02:00 in Vietnam
  copy_tags_to_snapshot   = true

  # The final snapshot is what survives make cloud-down; the instance's automated backups go with it.
  skip_final_snapshot       = false
  final_snapshot_identifier = "${var.project}-final-${random_id.final_snapshot.hex}"
  delete_automated_backups  = true

  auto_minor_version_upgrade = true
  apply_immediately          = true # a change takes effect now, not in the next maintenance window
  deletion_protection        = false

  lifecycle {
    # Both only matter when the instance is created. A plan in CI does not know which snapshot
    # the last cloud-up restored, and must neither replace the database because of it nor plan a
    # version change. A major upgrade is a planned change of its own, not a side effect.
    ignore_changes = [snapshot_identifier, engine_version]
  }
}

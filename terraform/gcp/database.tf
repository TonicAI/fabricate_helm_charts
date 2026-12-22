# Managed PostgreSQL on Cloud SQL (enable_rds), with no public address. The pods reach it through a Private Service
# Connect endpoint: an internal IP in the cluster's subnet that forwards to the instance. Unlike VPC peering (private
# services access), this needs no shared per-network connection, so it also works in projects that already use one, and
# it is removed cleanly on destroy.

locals {
  db_name     = "fabricate"
  db_username = "fabricate"
}

resource "google_project_service" "apis" {
  for_each = toset([
    "compute.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "sqladmin.googleapis.com",
    "storage.googleapis.com",
  ])

  project            = var.project_id
  service            = each.value
  disable_on_destroy = false
}

# Instance names cannot be reused for about a week after deletion, so add a random suffix.
resource "random_id" "db_suffix" {
  count = var.enable_rds ? 1 : 0

  byte_length = 3
}

resource "google_sql_database_instance" "this" {
  count = var.enable_rds ? 1 : 0

  project          = var.project_id
  name             = "${var.cluster}-pg-${random_id.db_suffix[0].hex}"
  region           = var.region
  database_version = "POSTGRES_${split(".", var.cloudsql_engine_version)[0]}"

  deletion_protection = var.cloudsql_deletion_protection

  settings {
    tier                        = var.cloudsql_tier
    edition                     = "ENTERPRISE"
    availability_type           = var.cloudsql_multi_zone ? "REGIONAL" : "ZONAL"
    disk_type                   = "PD_SSD"
    disk_size                   = var.cloudsql_allocated_storage
    disk_autoresize             = var.cloudsql_max_allocated_storage > 0
    disk_autoresize_limit       = var.cloudsql_max_allocated_storage > 0 ? var.cloudsql_max_allocated_storage : 0
    deletion_protection_enabled = var.cloudsql_deletion_protection

    user_labels = {
      project    = "fabricate"
      managed_by = "terraform"
    }

    # Automated daily backups plus point-in-time recovery (WAL archiving).
    backup_configuration {
      enabled                        = true
      start_time                     = "03:00"
      point_in_time_recovery_enabled = true
      transaction_log_retention_days = 7
      backup_retention_settings {
        retained_backups = var.cloudsql_backup_retention_days
        retention_unit   = "COUNT"
      }
    }

    # Private IP only; traffic stays inside the VPC.
    ip_configuration {
      ipv4_enabled = false
      ssl_mode     = "ALLOW_UNENCRYPTED_AND_ENCRYPTED"

      psc_config {
        psc_enabled               = true
        allowed_consumer_projects = [var.project_id]
      }
    }

    maintenance_window {
      day          = 7 # Sunday
      hour         = 4
      update_track = "stable"
    }

    insights_config {
      query_insights_enabled  = true
      query_plans_per_minute  = 5
      query_string_length     = 1024
      record_application_tags = false
      record_client_address   = false
    }

    database_flags {
      name  = "log_checkpoints"
      value = "on"
    }
    database_flags {
      name  = "log_lock_waits"
      value = "on"
    }
    database_flags {
      name  = "log_min_duration_statement"
      value = "1000"
    }
  }

  depends_on = [google_project_service.apis]
}

resource "google_sql_database" "fabricate" {
  count = var.enable_rds ? 1 : 0

  project  = var.project_id
  instance = google_sql_database_instance.this[0].name
  name     = local.db_name

  # The whole instance is deleted on destroy; dropping the database separately fails while clients are connected.
  deletion_policy = "ABANDON"
}

resource "google_sql_user" "fabricate" {
  count = var.enable_rds ? 1 : 0

  project  = var.project_id
  instance = google_sql_database_instance.this[0].name
  name     = local.db_username
  password = var.database_password

  # Same: the user cannot be dropped while it owns objects; it goes away with the instance.
  deletion_policy = "ABANDON"
}

# Private Service Connect endpoint: an internal address in the default subnet that forwards to the Cloud SQL instance.
resource "google_compute_address" "sql" {
  count = var.enable_rds ? 1 : 0

  project      = var.project_id
  name         = "${var.cluster}-sql"
  region       = var.region
  address_type = "INTERNAL"
  subnetwork   = "projects/${var.project_id}/regions/${var.region}/subnetworks/default"

  depends_on = [google_project_service.apis]
}

resource "google_compute_forwarding_rule" "sql" {
  count = var.enable_rds ? 1 : 0

  project               = var.project_id
  name                  = "${var.cluster}-sql"
  region                = var.region
  network               = "projects/${var.project_id}/global/networks/default"
  ip_address            = google_compute_address.sql[0].id
  target                = google_sql_database_instance.this[0].psc_service_attachment_link
  load_balancing_scheme = ""
}

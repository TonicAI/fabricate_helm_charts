# Cloud Storage bucket for Fabricate's generated files (Active Storage).
# The Fabricate image only includes the S3 SDK, so the app reaches this bucket through the GCS S3-compatible (XML
# interoperability) endpoint using HMAC keys of the application service account (iam.tf).

resource "google_storage_bucket" "storage" {
  project  = var.project_id
  name     = "${var.project_id}-${var.cluster}-storage"
  location = var.region

  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = var.gcs_force_destroy

  # Recover overwritten or deleted objects: versioning, a soft-delete window, and old versions expire after 30 days.
  versioning {
    enabled = true
  }

  soft_delete_policy {
    retention_duration_seconds = 7 * 24 * 3600
  }

  lifecycle_rule {
    condition {
      days_since_noncurrent_time = 30
      with_state                 = "ARCHIVED"
    }
    action {
      type = "Delete"
    }
  }

  depends_on = [google_project_service.apis]
}

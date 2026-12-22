# Service accounts, least privilege.
#   app   - used by the Fabricate pods (web, worker, sidecar) through Workload Identity: object read/write on the one bucket
#           (nothing else; the database is reached by password over private IP, so no Cloud SQL role). Its HMAC key is used for the S3-compatible storage API (storage.tf).
#   nodes - used by the GKE nodes instead of the default Compute Engine service account: logging, metrics, image pulls.

locals {
  # Kubernetes service account that the chart creates (helm_service_account output); must match the binding below.
  k8s_service_account_name = "fabricate"
}

resource "google_service_account" "app" {
  project      = var.project_id
  account_id   = substr("${var.cluster}-app", 0, 30)
  display_name = "Fabricate application (${var.cluster})"

  depends_on = [google_project_service.apis]
}

resource "google_storage_bucket_iam_member" "app_storage" {
  bucket = google_storage_bucket.storage.name
  role   = "roles/storage.objectUser"
  member = "serviceAccount:${google_service_account.app.email}"
}

# Lets the Kubernetes service account act as the Google service account (pods get its identity without key files).
resource "google_service_account_iam_member" "app_workload_identity" {
  service_account_id = google_service_account.app.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[${var.helm_namespace}/${local.k8s_service_account_name}]"

  depends_on = [google_container_cluster.primary]
}

resource "google_storage_hmac_key" "app" {
  project               = var.project_id
  service_account_email = google_service_account.app.email
}

resource "google_service_account" "nodes" {
  project      = var.project_id
  account_id   = substr("${var.cluster}-nodes", 0, 30)
  display_name = "GKE nodes (${var.cluster})"

  depends_on = [google_project_service.apis]
}

resource "google_project_iam_member" "nodes" {
  for_each = toset([
    "roles/logging.logWriter",
    "roles/monitoring.metricWriter",
    "roles/monitoring.viewer",
    "roles/stackdriver.resourceMetadata.writer",
    "roles/artifactregistry.reader",
  ])

  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.nodes.email}"
}

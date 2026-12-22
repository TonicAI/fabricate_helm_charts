# Customer managed key for Kubernetes Secrets envelope encryption (gke_secrets_encryption), rotated every 90 days.
# Key rings cannot be deleted in Cloud KMS, so the name carries a random suffix (re-creating the cluster never clashes).

resource "google_project_service" "kms" {
  count = var.gke_secrets_encryption ? 1 : 0

  project            = var.project_id
  service            = "cloudkms.googleapis.com"
  disable_on_destroy = false
}

resource "random_id" "kms_suffix" {
  byte_length = 3
}

resource "google_kms_key_ring" "gke" {
  count = var.gke_secrets_encryption ? 1 : 0

  project  = var.project_id
  name     = "${var.cluster}-${random_id.kms_suffix.hex}"
  location = var.region

  depends_on = [google_project_service.kms]
}

resource "google_kms_crypto_key" "gke_secrets" {
  count = var.gke_secrets_encryption ? 1 : 0

  name            = "gke-secrets"
  key_ring        = google_kms_key_ring.gke[0].id
  rotation_period = "7776000s"

  lifecycle {
    prevent_destroy = false
  }
}

# The GKE service agent encrypts / decrypts the Secrets with the key (nothing else gets access to it).
resource "google_kms_crypto_key_iam_member" "gke_secrets" {
  count = var.gke_secrets_encryption ? 1 : 0

  crypto_key_id = google_kms_crypto_key.gke_secrets[0].id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:service-${data.google_project.current.number}@container-engine-robot.iam.gserviceaccount.com"

  depends_on = [google_project_service.container]
}

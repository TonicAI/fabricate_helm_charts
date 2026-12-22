output "host" {
  value = "https://${google_container_cluster.primary.endpoint}"
}

output "ca_certificate" {
  value = base64decode(google_container_cluster.primary.master_auth[0].cluster_ca_certificate)
}

# GCP access tokens last an hour, so a static token is enough (no exec credential plugin needed).
output "token" {
  value     = data.google_client_config.default.access_token
  sensitive = true
}

output "exec" {
  value = null
}

# Workload Identity: the Kubernetes service account maps to the application Google service account (iam.tf).
output "helm_service_account" {
  value = {
    create = true
    name   = local.k8s_service_account_name
    annotations = {
      "iam.gke.io/gcp-service-account" = google_service_account.app.email
    }
  }
}

# GKE PD CSI driver implements VOLUME_MOUNT_GROUP; fsGroup alone is sufficient.
# GKE Autopilot blocks runAsUser: 0, so initChown must stay disabled.
output "helm_volumes_security" {
  value = {
    volumesSecurity = {
      initChown = { enabled = false }
    }
  }
}

# Multi-zone Fabricate workloads use RWO PD claims (data, postgresql).
# Immediate default StorageClasses pin each PVC to arbitrary zones → scheduling conflict.
output "helm_extra_values" {
  value = {
    # GKE FrontendConfig: redirect HTTP to HTTPS on the load balancer (referenced by the Ingress annotation).
    additionalResources = local.https_on ? [
      {
        apiVersion = "networking.gke.io/v1beta1"
        kind       = "FrontendConfig"
        metadata   = { name = local.frontend_config_name }
        spec       = { redirectToHttps = { enabled = true, responseCodeName = "MOVED_PERMANENTLY_DEFAULT" } }
      },
    ] : []

    # web and worker share the RWO PD data volume: keep them on one node so they move together on node replacement.
    podColocation = { enabled = true }

    # PostgreSQL runs on Cloud SQL (enable_rds), otherwise as a pod in the cluster; Redis stays in the cluster. Sizing for an 8 GiB node (as on AWS): requests ~2.5 GiB /
    # 0.7 CPU in total (web needs a 4 GiB limit: the app checks the container memory), leaving room for a surge web pod.
    services = {
      postgresql = { enabled = !var.enable_rds }
      redis      = { enabled = true }
      web = {
        rollingUpdate = { maxSurge = 1, maxUnavailable = 0 }
        cpu           = { min = "300m", max = "2000m" }
        memory        = { min = "1Gi", max = "4Gi" }
      }
      worker = {
        cpu    = { min = "300m", max = "2000m" }
        memory = { min = "1Gi", max = "4Gi" }
      }
      sidecar = {
        cpu    = { min = "100m", max = "1000m" }
        memory = { min = "512Mi", max = "1Gi" }
      }
    }
    # GKE Arm node pools taint kubernetes.io/arch=arm64:NoSchedule — required for scheduling.
    tolerations = [
      {
        key      = "kubernetes.io/arch"
        operator = "Equal"
        value    = "arm64"
        effect   = "NoSchedule"
      },
    ]
    volumesProvisioning = {
      delayedBindingStorageClass = {
        enabled              = true
        provisioner          = "pd.csi.storage.gke.io"
        reclaimPolicy        = "Delete"
        allowVolumeExpansion = true
        parameters = {
          type = var.gke_disk_type
        }
      }
    }
  }
}

# Cloud SQL (private IP) and Cloud Storage settings, merged into Helm values.env by the root module.
# Storage uses the GCS S3-compatible endpoint (the image has the S3 SDK only) with HMAC keys.
output "helm_env" {
  value = merge({
    FABRICATE_DATABASE_NAME     = local.db_name
    FABRICATE_DATABASE_USERNAME = local.db_username
    FABRICATE_DATABASE_PASSWORD = var.database_password
    }, var.enable_rds ? {
    # Managed Cloud SQL. Without it the chart runs PostgreSQL in the cluster and sets the host and port itself.
    FABRICATE_DATABASE_HOST = google_compute_address.sql[0].address
    FABRICATE_DATABASE_PORT = "5432"
    } : {}, {

    FABRICATE_STORAGE_SERVICE       = "amazon"
    FABRICATE_S3_BUCKET             = google_storage_bucket.storage.name
    FABRICATE_AWS_REGION            = var.region
    FABRICATE_AWS_ENDPOINT          = "https://storage.googleapis.com"
    FABRICATE_S3_FORCE_PATH_STYLE   = "true"
    FABRICATE_AWS_ACCESS_KEY_ID     = google_storage_hmac_key.app.access_id
    FABRICATE_AWS_SECRET_ACCESS_KEY = google_storage_hmac_key.app.secret

    FABRICATE_PROTOCOL = local.https_on ? "https" : "http"
    FABRICATE_HOST     = local.default_host

    FABRICATE_REDIS_PASSWORD = var.redis_password
    # Pool size must exceed Sidekiq concurrency.
    FABRICATE_SIDEKIQ_CONCURRENCY = "10"
    FABRICATE_DB_POOL_SIZE        = "20"
  })
  sensitive = true
}

output "database_instance" {
  value = var.enable_rds ? google_sql_database_instance.this[0].name : null
}

output "storage_bucket" {
  value = google_storage_bucket.storage.name
}

output "app_service_account" {
  value = google_service_account.app.email
}

# No log collector on GCP (GKE ships logs to Cloud Logging by default).
output "log_collector" {
  value = null
}

# Ingress annotations merged into ingress.annotations by the root module: the reserved static IP, plus (with HTTPS) the
# certificate and the FrontendConfig that redirects HTTP to HTTPS.
output "helm_ingress_annotations" {
  # Makes the Helm release depend on lb_cleanup, so on destroy the release goes first, then the cleanup waits.
  depends_on = [terraform_data.lb_cleanup]

  value = merge(
    { "kubernetes.io/ingress.global-static-ip-name" = google_compute_global_address.ingress.name },
    local.https_on ? {
      "ingress.gcp.kubernetes.io/pre-shared-cert" = local.certificate_name
      "networking.gke.io/v1beta1.FrontendConfig"  = local.frontend_config_name
    } : {},
  )
}

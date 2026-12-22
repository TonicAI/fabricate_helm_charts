provider "google" {
  project = var.project_id
  region  = var.region

  default_labels = merge(
    {
      project    = "fabricate"
      managed_by = "terraform"
    },
    var.tags,
  )
}

data "google_client_config" "default" {}

data "google_project" "current" {
  project_id = var.project_id
}

# Default `gke_machine_type` = Arm c4a-standard-2 (8 GiB); node zone [region]-b when unset (one node, like AWS).
locals {
  gke_node_locations = length(var.gke_node_locations) > 0 ? var.gke_node_locations : ["${var.region}-b"]
}

resource "google_project_service" "container" {
  project = var.project_id
  service = "container.googleapis.com"

  disable_on_destroy = false
}

# -----------------------------
# GKE STANDARD CLUSTER
# -----------------------------
# Fabricate deno_sandbox requires Landlock ABI V3 (CONFIG_SECURITY_LANDLOCK + kernel 6.2+).
# GKE Autopilot always uses COS, which is built without Landlock — not usable for Fabricate.
# Ubuntu GKE nodes (linux-gke) include Landlock; verify after deploy (see README).
resource "google_container_cluster" "primary" {
  project  = var.project_id
  name     = var.cluster
  location = var.region

  deletion_protection = false

  release_channel {
    channel = "REGULAR"
  }

  network    = "default"
  subnetwork = "default"

  node_locations = local.gke_node_locations

  ip_allocation_policy {}

  # Public API endpoint restricted to gke_public_access_cidrs (nodes and pods reach it privately).
  master_authorized_networks_config {
    dynamic "cidr_blocks" {
      for_each = var.gke_public_access_cidrs
      content {
        cidr_block   = cidr_blocks.value
        display_name = cidr_blocks.value
      }
    }
  }

  # Kubernetes Secrets envelope-encrypted with a customer managed KMS key (kms.tf).
  dynamic "database_encryption" {
    for_each = var.gke_secrets_encryption ? [1] : []
    content {
      state    = "ENCRYPTED"
      key_name = google_kms_crypto_key.gke_secrets[0].id
    }
  }

  # Control plane logs (API server, scheduler, controller manager) in addition to system and workload logs.
  logging_config {
    enable_components = ["SYSTEM_COMPONENTS", "WORKLOADS", "APISERVER", "SCHEDULER", "CONTROLLER_MANAGER"]
  }

  workload_identity_config {
    workload_pool = "${data.google_project.current.project_id}.svc.id.goog"
  }

  addons_config {
    http_load_balancing {
      disabled = false
    }
  }

  remove_default_node_pool = true
  initial_node_count       = 1

  node_config {
    oauth_scopes = [
      "https://www.googleapis.com/auth/cloud-platform",
    ]
  }

  depends_on = [
    google_project_service.container,
    google_kms_crypto_key_iam_member.gke_secrets,
  ]

  lifecycle {
    precondition {
      condition     = var.gke_node_image_type == "UBUNTU_CONTAINERD"
      error_message = "Fabricate requires UBUNTU_CONTAINERD nodes (Landlock). COS_CONTAINERD disables CONFIG_SECURITY_LANDLOCK."
    }
  }
}

resource "google_container_node_pool" "primary" {
  project  = var.project_id
  name     = "${var.cluster}-pool"
  location = var.region
  cluster  = google_container_cluster.primary.name

  node_count = var.gke_nodes_count

  management {
    auto_repair  = true
    auto_upgrade = true
  }

  node_config {
    machine_type = var.gke_machine_type
    disk_size_gb = var.gke_disk_size_gb
    disk_type    = var.gke_disk_type
    image_type   = var.gke_node_image_type

    service_account = google_service_account.nodes.email

    workload_metadata_config {
      mode = "GKE_METADATA"
    }

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }

    oauth_scopes = [
      "https://www.googleapis.com/auth/cloud-platform",
    ]

    labels = {
      fabricate = "node"
    }
  }

  depends_on = [
    google_container_cluster.primary,
    google_project_iam_member.nodes,
  ]
}

# IngressClass "gce" is created by GKE when the HTTP load balancing addon is enabled (addons_config above).
# Do not manage it with the Kubernetes provider here — during cluster updates Terraform refresh can run
# before the API endpoint is reachable and fail with localhost:80 connection refused.

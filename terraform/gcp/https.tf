# HTTPS for the GKE external Application Load Balancer, mirroring the AWS module (https.tf).
#   - A global static IP is reserved, so the address (and the default <ip>.nip.io host) survives ingress re-creation.
#   - The certificate is the Compute Engine SSL certificate named in var.https_cert_name when set (for example a
#     Google-managed one for your domain); otherwise a self-signed certificate is generated here on the first apply
#     (valid until 2050; browsers show a warning).
#   - Ingress annotations attach the static IP and certificate; a FrontendConfig redirects HTTP:80 -> HTTPS:443.
#   - FABRICATE_PROTOCOL is set to https (outputs.tf).

locals {
  https_on          = var.enable_https
  needs_self_signed = local.https_on && var.https_cert_name == ""

  certificate_name = !local.https_on ? "" : (
    var.https_cert_name != "" ? var.https_cert_name : google_compute_ssl_certificate.self_signed[0].name
  )

  # Chart ingress name: <app>-<environment>-ingress (the root module's name_prefix).
  ingress_name = "${var.name_prefix}-ingress"

  # Name of the FrontendConfig (additionalResources in outputs.tf) that the Ingress annotation points to.
  frontend_config_name = "${var.name_prefix}-https-redirect"

  # Default host when values.yaml leaves FABRICATE_HOST empty: <static ip>.nip.io (a domain in values.yaml or in
  # fabricate_env wins).
  values_host  = try(yamldecode(file("${path.module}/../../values.yaml")).env.FABRICATE_HOST, "")
  default_host = local.values_host != "" ? local.values_host : "${google_compute_global_address.ingress.address}.nip.io"
}

resource "google_compute_global_address" "ingress" {
  project      = var.project_id
  name         = "${var.cluster}-ingress"
  address_type = "EXTERNAL"
  ip_version   = "IPV4"

  depends_on = [google_project_service.apis]
}

resource "tls_private_key" "self_signed" {
  count = local.needs_self_signed ? 1 : 0

  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

resource "tls_self_signed_cert" "self_signed" {
  count = local.needs_self_signed ? 1 : 0

  private_key_pem = tls_private_key.self_signed[0].private_key_pem

  subject {
    common_name  = "fabricate.localhost"
    organization = "Fabricate"
  }

  dns_names             = ["fabricate.localhost"]
  validity_period_hours = 212256 # ~24 years: valid until the end of 2050 when created in 2026
  allowed_uses          = ["digital_signature", "server_auth"]
}

resource "google_compute_ssl_certificate" "self_signed" {
  count = local.needs_self_signed ? 1 : 0

  project     = var.project_id
  name_prefix = "${var.cluster}-"
  private_key = tls_private_key.self_signed[0].private_key_pem
  certificate = tls_self_signed_cert.self_signed[0].cert_pem

  lifecycle {
    create_before_destroy = true
  }
}

# On destroy, the GKE ingress controller removes the load balancer objects (forwarding rules, proxies, URL maps) a few
# minutes after the Ingress is deleted. Deleting the certificate, the static IP or the cluster before that finishes
# fails ("already being used by ...") or leaves orphans. This waits for them to disappear first (best effort, up to
# 10 minutes). It runs after the Helm release is removed (the ingress annotations output depends on it) and before the
# certificate, the IP and the cluster are deleted.
resource "terraform_data" "lb_cleanup" {
  input = {
    project = var.project_id
    ingress = "${var.helm_namespace}/${local.ingress_name}"
  }

  depends_on = [
    google_container_cluster.primary,
    google_compute_ssl_certificate.self_signed,
    google_compute_global_address.ingress,
  ]

  provisioner "local-exec" {
    when        = destroy
    interpreter = ["/bin/bash", "-c"]
    command     = <<-EOT
      command -v gcloud >/dev/null || { echo "gcloud not found: not waiting for the load balancer cleanup" >&2; exit 0; }
      for i in $(seq 1 60); do
        n=0
        for kind in forwarding-rules target-https-proxies target-http-proxies url-maps; do
          c=$(gcloud compute $kind list --project "$PROJECT" --filter="description~$INGRESS" --format='value(name)' 2>/dev/null | wc -l)
          n=$((n + c))
        done
        [ "$n" -eq 0 ] && exit 0
        echo "Waiting for $n load balancer object(s) of ingress $INGRESS to be removed..."
        sleep 10
      done
      echo "WARNING: load balancer objects still present after 10 minutes; continuing." >&2
    EOT
    environment = {
      PROJECT = self.input.project
      INGRESS = self.input.ingress
    }
  }
}

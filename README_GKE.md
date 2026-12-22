# Deploying on GCP GKE

> **Before you start:** review the [Requirements](README.md#requirements) and the [Fabricate Requirements](README.md#fabricate-requirements).
>
> [← Back to the main README](README.md)

## 1. Authenticate and choose the project

```bash
gcloud auth login                                  # for the gcloud commands
gcloud auth application-default login             # for Terraform
gcloud config set project <project-id>
```

Your account needs permission to create the resources below, for example the `Owner` role on the project. Terraform enables the Google APIs it needs (Kubernetes Engine, Compute Engine, Cloud SQL Admin, Cloud Storage, IAM, Cloud KMS). Billing must be enabled for the project.

On Google Cloud Platform (GCP), Terraform creates:

- **A GKE Standard cluster** with Ubuntu nodes. Standard with Ubuntu is required, because `deno_sandbox` needs Landlock, which is not available on Autopilot / COS. By default the nodes are Arm (`c4a-standard-4`, 4 vCPU and 16 GiB, Hyperdisk boot disks), one node in one zone like on AWS (set `gke_node_locations` for more zones). The chart tolerates the `kubernetes.io/arch=arm64` taint.
- **Cloud SQL for PostgreSQL** with no public address, automated daily backups and point-in-time recovery. Like on AWS it runs in a single zone; set `cloudsql_multi_zone = true` for a standby in a second zone. The pods reach it through a Private Service Connect endpoint (an internal IP in the `default` network and subnet, which must exist)
- **A Cloud Storage bucket** for the generated files (private, versioned, with soft delete).
- **Service accounts** with least-privilege roles: one for the pods (read and write objects in that one bucket, through Workload Identity) and one for the nodes (logging, metrics and image pulls only).
- **A Cloud KMS key** that encrypts the Kubernetes Secrets in the control plane.
- **A global static IP** and the HTTPS load balancer settings (certificate and HTTP to HTTPS redirect).

Redis runs **in the cluster** (a StatefulSet with a PVC).

Everything is encrypted at rest. Cloud SQL, the bucket and the disks use Google-managed encryption keys, which are always on.

GKE-only settings are in [terraform/gcp/variables.tf](terraform/gcp/variables.tf).

## 2. Copy the Terraform variables template

```bash
cp terraform/gcp.tfvars.example terraform/terraform.tfvars
```

In `terraform.tfvars`, set your project, region, and cluster name:

```hcl
cloud      = "gcp"
project_id = "your-gcp-project-id"
region     = "us-east1"
cluster    = "fabricate-gke"
```

You don't need to set database, Redis or storage values. Terraform generates and wires them for you.

### Choose the machine type

The default Arm machine type (`c4a-standard-4`) must exist in your region's zones (it does in most regions, including `us-east1` and `us-central1`). Check a zone:

```bash
gcloud compute machine-types list --zones=us-east1-b --filter=name:c4a-standard-4
```

For x86, set both `gke_machine_type` (for example `"e2-standard-4"`) and `gke_disk_type = "pd-balanced"`: Arm C4A machines only support Hyperdisk, and x86 `e2` machines only support Persistent Disk.

### Optional settings

Set these in `terraform.tfvars`, if needed. The defaults are shown in [terraform/gcp/variables.tf](terraform/gcp/variables.tf).

| Variable | What it does |
|----------|--------------|
| `gke_machine_type`, `gke_nodes_count`, `gke_node_locations`, `gke_disk_type`, `gke_disk_size_gb` | Node VM type, nodes per zone, zones (default: one zone, the region's `-b`), and disks |
| `gke_public_access_cidrs` | CIDR blocks allowed to reach the Kubernetes API (default: the whole internet). For example `["203.0.113.10/32"]`. Include the address that runs Terraform |
| `gke_secrets_encryption` | Encrypt Kubernetes Secrets with a Cloud KMS key (default `true`) |
| `enable_rds` | `true` (default) uses Cloud SQL. With `enable_rds = false`, Terraform skips Cloud SQL and runs PostgreSQL as a pod in the cluster, as on AWS |
| `cloudsql_engine_version`, `cloudsql_tier`, `cloudsql_allocated_storage`, `cloudsql_max_allocated_storage` | Cloud SQL size (defaults: PostgreSQL `16`, `db-custom-2-7680`, 20 GiB, autoscaling up to 100 GiB; `0` disables autoscaling), like `rds_engine_version`, `rds_instance_class`, `rds_allocated_storage` and `rds_max_allocated_storage` on AWS |
| `cloudsql_multi_zone` | Standby in another zone with automatic failover (default `false`, like `rds_multi_az` on AWS). Set `true` for production |
| `cloudsql_backup_retention_days` | Automated daily backups to keep (default 14, like `rds_backup_retention_days` on AWS) |
| `cloudsql_deletion_protection` | Block deleting the database (default `false`, like `rds_deletion_protection` on AWS). Set `true` for production |
| `gcs_force_destroy` | Empty and delete the bucket on destroy even when it holds files (default `true`, like `s3_force_destroy` on AWS). Set `false` to make destroy fail while it holds data |
| `enable_https`, `https_cert_name` | HTTPS settings (see [step 7](#7-finish-the-https-certificate-setup)) |

On GCP, the following AWS-only options have no effect: `enable_alb`, `https_cert_arn`, `enable_elasticache`, `enable_bedrock`, `enable_ses`, `ses_email`, `vpc_id`, `vpc_subnet_ids`.

## 3. Copy the Helm chart values template

```bash
cp values.example.yaml values.yaml
```

`values.yaml` holds the chart settings. The Helm chart stores all of the provided environment variables and secrets in Kubernetes Secrets.

On each deployment, the Helm chart updates any non-empty values. Values that are empty keep the value that the previous deployment stored in the Secret.

### Set the domain and the admin email address

In `values.yaml`, under `env`, set your Fabricate domain and the admin email address:

```yaml
env:
  FABRICATE_HOST: "fabricate.example.com"      # The domain you will use. Point its DNS at the load balancer (step 5).
  FABRICATE_ADMIN_EMAIL: "admin@example.com"   # Becomes the admin after signup
```

If you don't have a domain yet, leave `FABRICATE_HOST` empty: Terraform then uses `<static ip>.nip.io`, which resolves to the load balancer.

### Populating the credentials into Secrets

On the first deployment, in `values.yaml`, to populate the Quay.io pull credentials into Secrets:

```yaml
registry:
  username: "<username>"
  password: "<password>"
```

You can also put the credentials into Secrets manually.

After the first deployment succeeds, you can delete the Quay.io credentials and the mailbox password.

Don't commit `values.yaml` or store Secrets in files that you share.

## 4. Run Terraform

```bash
cd terraform
terraform init -upgrade
terraform plan
terraform apply
```

The first provisioning and deployment takes roughly 20–30 minutes. Cloud SQL (high availability) and the GKE cluster are the slow parts.

This:

1. Provisions the GKE cluster, Cloud SQL, the bucket, the service accounts, the KMS key, the static IP and the certificate.
2. Installs the Helm chart.
3. Waits up to `wait_for_ingress_timeout` (default 900 s) for the load balancer.
4. Prints the load balancer as `fabricate_ingress_address`.

```
Outputs:

fabricate_ingress_address   = "203.0.113.10"
```

The load balancer needs a few more minutes after Terraform finishes before it answers (404 or 502 at first is normal).

Terraform then checks that the workloads are ready.

- If a pod is stuck on an image pull or container error, it fails right away, and prints the pod status and warning events.
- Otherwise, it waits up to `helm_timeout`.

On slow clusters, if the workload times out, raise `helm_timeout`, then re-run `terraform apply`.

Do not run two Terraform commands at once, which causes a state lock.

Connect kubectl and check the pods:

```bash
gcloud container clusters get-credentials fabricate-gke --region us-east1 --project <project-id>
kubectl get pods -n fabricate
```

Sensitive values are hidden in the Terraform outputs.

Print any output later with `terraform output <name>`. To include Secrets, add `-raw`.

Because the Secrets are also in the Terraform state, either protect the state, or use a remote backend with encryption.

## 5. Finish the domain DNS setup

`FABRICATE_HOST` must match the domain you browse to. Otherwise, requests are rejected.

1. In your DNS provider, create an `A` record for your real domain (for example, `fabricate.example.com`) that points at the load balancer IP from `terraform output fabricate_ingress_address`. It is a reserved static IP, so it doesn't change.
2. In `values.yaml`, make sure that `FABRICATE_HOST` is set to that domain.
3. Run `terraform apply`.

If you don't have a real working domain, leave `FABRICATE_HOST` empty to use `<static ip>.nip.io`.

## 6. Finish the SMTP setup

To finish the initial admin user signup, Fabricate requires a working SMTP server.

In `values.yaml`, under `env`, set the SMTP server. The example below is for a Gmail mailbox:

```yaml
env:
  FABRICATE_MAIL_ADDRESS: "smtp.gmail.com"
  FABRICATE_MAIL_PORT: "587"
  FABRICATE_MAIL_USER_NAME: "your.mailbox@gmail.com"
  FABRICATE_MAIL_PASSWORD: "<gmail app password>"
  FABRICATE_MAIL_FROM: "your.mailbox@gmail.com"
```

For example, the SMTP server can be a new `fabricate@example.com` mailbox under your organization.

1. Turn on 2-Step Verification for the Google account.
2. Create an App password. In the Google Account, go to Security, then App passwords.
3. Use that app password as `FABRICATE_MAIL_PASSWORD`.
4. Use the full Gmail address as `FABRICATE_MAIL_USER_NAME` and `FABRICATE_MAIL_FROM`.
5. Run `terraform apply`.

Gmail limits the number of emails you can send per day. For production, use a dedicated mail service or your organization's SMTP server.

Unlike AWS, where Terraform sets up Amazon SES, Google Cloud has no outgoing email service, so on GCP you always provide the SMTP server yourself.

## 7. Finish the HTTPS certificate setup

Terraform reserves a global static IP for the load balancer (it stays the same when the ingress is re-created) and serves HTTPS with a self-signed certificate, redirecting HTTP to HTTPS. If you only want to test the deployment, you can skip this step and accept the browser warning. When `FABRICATE_HOST` is empty, it defaults to `<static ip>.nip.io`.

To use a trusted certificate for your domain:

1. Create an `A` record for your domain that points at `terraform output fabricate_ingress_address`.
2. Create a Google-managed certificate for the domain (it becomes active once the DNS record resolves):

   ```bash
   gcloud compute ssl-certificates create fabricate-cert --domains fabricate.example.com --global --project <project-id>
   ```

3. In `terraform.tfvars`, set `https_cert_name = "fabricate-cert"`.
4. Set `FABRICATE_HOST` to the domain in `values.yaml`, then run `terraform apply`.

To serve plain HTTP only, set `enable_https = false` in `terraform.tfvars`.

## 8. Open Fabricate

Open your Fabricate domain. For example, `https://fabricate.example.com`.

You should see the Fabricate setup wizard with the compatibility check.

![Fabricate Setup](.github/assets/setup.png)
![Fabricate Setup Compatibility](.github/assets/compatibility.png)

Continue with the setup in Fabricate to configure the license, telemetry and the first admin account.

## Environment variables that Terraform sets up automatically

On GCP, Terraform sets these values for you (you don't need them in `values.yaml`), and the chart stores them with the rest of the app configuration in the Kubernetes Secret `<app>-<environment>-env` (default `fabricate-prod-env`):

| Keys | Where they come from |
|------|----------------------|
| `SECRET_KEY_BASE` | generated |
| `FABRICATE_DATABASE_HOST`, `_PORT`, `_NAME`, `_USERNAME`, `_PASSWORD` | The Cloud SQL instance (reached through a Private Service Connect endpoint; the password is generated) |
| `FABRICATE_REDIS_URL`, `FABRICATE_REDIS_PASSWORD` | The in-cluster Redis that the chart deploys (the password is generated) |
| `FABRICATE_STORAGE_SERVICE` (`amazon`), `FABRICATE_S3_BUCKET`, `FABRICATE_AWS_REGION`, `FABRICATE_AWS_ENDPOINT`, `FABRICATE_S3_FORCE_PATH_STYLE`, `FABRICATE_AWS_ACCESS_KEY_ID`, `FABRICATE_AWS_SECRET_ACCESS_KEY` | The Cloud Storage bucket created by Terraform. The Fabricate image only includes the S3 client, so it talks to the bucket through Cloud Storage's S3-compatible endpoint (`https://storage.googleapis.com`) with HMAC keys of the pods' service account |
| `FABRICATE_PROTOCOL` | `https` when `enable_https` is on, otherwise `http` |
| `FABRICATE_HOST` | `<static ip>.nip.io`, unless you set a domain in `values.yaml` or in `fabricate_env` |
| `FABRICATE_SIDEKIQ_CONCURRENCY`, `FABRICATE_DB_POOL_SIZE` | `10` and `20` |

Everything else comes from `env` in `values.yaml` (for example `FABRICATE_HOST`, `FABRICATE_ADMIN_EMAIL`, and the SMTP settings) or from the chart defaults. To override any value above, or to redeploy the pods (bump `FABRICATE_DEPLOYMENT`), set it in `fabricate_env` in `terraform.tfvars`. That wins over everything else.

List the keys in your cluster (names only), or read one value:

```bash
kubectl get secret -n fabricate fabricate-prod-env -o json | python3 -c 'import json,sys; print("\n".join(sorted(json.load(sys.stdin)["data"])))'
kubectl get secret -n fabricate fabricate-prod-env -o jsonpath='{.data.FABRICATE_S3_BUCKET}' | base64 -d
```

## Cheat sheet

Commands that aren't covered in the other sections. Run the `terraform` ones from the `terraform/` folder.

```bash
# connect kubectl to the cluster
gcloud container clusters get-credentials fabricate-gke --region us-east1 --project <project-id>    # your cluster values

# re-deploy the pods without other changes: bump FABRICATE_DEPLOYMENT in fabricate_env (for example "1" -> "2"),
# then terraform apply (the env Secret changes, so the pods roll)

# force Helm to re-create the release (this deletes the PVCs and their data!)
terraform apply -replace='helm_release.fabricate[0]'
```

## Upgrading

To upgrade, in `values.yaml`, set both images to the same desired version, for example:

- `quay.io/tonicai/fabricate:5.0.0` (for `web` and `worker`)
- `quay.io/tonicai/fabricate-html-to-pdf-sidecar:5.0.0` (for `sidecar`)

Then run:

```bash
terraform apply
```

To find the latest version, see the [Fabricate release notes](https://www.tonic.ai/product-release-notes/fabricate).

NOTE: Before you upgrade, make sure you have a recent backup of the database, for example an on-demand Cloud SQL backup: `gcloud sql backups create --instance <instance> --project <project-id>`. Automated backups run daily, with point-in-time recovery.

## Teardown

To remove everything Terraform created, run from the `terraform/` folder:

```bash
terraform destroy
```

This is permanent. Terraform removes the Helm releases first (with their PVCs and volumes), waits up to 10 minutes for GKE to remove the load balancer it created for the ingress (this needs `gcloud`), then removes the Google Cloud resources:

- **Cloud SQL:** the instance and its automated backups are deleted (unlike AWS, no final snapshot is kept: take an on-demand backup first if you need the data). Destroy fails while `cloudsql_deletion_protection` is `true`: set it to `false`, run `terraform apply`, then `terraform destroy`.
- **Cloud Storage:** the bucket is emptied and then deleted (`gcs_force_destroy = true`, the default). Set it to `false` to make destroy fail while the bucket still holds data.
- **Redis** has no snapshot, its data is lost.
- **The Cloud KMS key ring** can't be deleted in Google Cloud. Only the key version is destroyed (after the waiting period), which is free.

## Troubleshooting

Start here:

```bash
kubectl get nodes,pods,pvc -n fabricate                           # are nodes up, pods Running, PVCs Bound?
kubectl describe pod -n fabricate <pod>                           # Events at the bottom show why a pod fails
kubectl logs -n fabricate deploy/fabricate-prod-web --tail=50     # also -worker; add --previous after a crash
```

**`terraform apply` is stuck on Helm.** The release waits for its pods to become ready. Find out why they aren't (Pending or crashing, see below), or raise `helm_timeout`.

**Pods are `Pending`.**
- *No nodes or pods don't fit:* Redis runs in the cluster next to web, worker and sidecar. Check `kubectl get nodes` and `kubectl describe pod`, and the node pool settings in [terraform/gcp/variables.tf](terraform/gcp/variables.tf).
- *Nodes fail to create (`hyperdisk-balanced disk type cannot be used by e2-...`):* the machine type and disk type don't match. Arm C4A needs `gke_disk_type = "hyperdisk-balanced"`, x86 needs `pd-balanced`. GKE can't change the machine type or disk type of an existing node pool in place: replace it with `terraform apply -replace='module.cluster.google_container_node_pool.primary'`.
- *Machine type not available in the zone:* check the zones with `gcloud compute machine-types list --zones=<zone> --filter=name:<type>` and set `gke_node_locations`.
- *"didn't match PersistentVolume's node affinity":* web and worker share one data volume. Keep `podColocation` on. `storageClassName` on existing PVCs is immutable: delete the PVCs and let Helm recreate them.
- *Untolerated taints or no arm64 image:* the node pools are Arm by default. The chart tolerations are set in [terraform/gcp/outputs.tf](terraform/gcp/outputs.tf). Check the node taints and extend `tolerations` if needed.

**Containers crash or restart (`CrashLoopBackOff`).** Read the first lines of `kubectl logs -n fabricate <pod> --previous`. Usual causes:
- `Missing service adapter` or `No region was provided` (storage): `FABRICATE_STORAGE_SERVICE` must be `amazon`, and `FABRICATE_AWS_ENDPOINT` must be set. Don't set `FABRICATE_STORAGE_SERVICE` to `google` in `values.yaml`: the image has no Google storage adapter.
- Can't reach Cloud SQL: it has no public address and accepts connections only through its Private Service Connect endpoint. Check that the Private Service Connect endpoint exists (`gcloud compute forwarding-rules list`) and that the cluster uses the `default` network.
- `Permission denied` on the data volume: Fabricate runs as a non-root user. The chart sets `volumesSecurity` to handle ownership. Check with `kubectl exec -n fabricate deploy/fabricate-prod-worker -- sh -c 'id; touch /mnt/fabricate/data/.w && echo writable'`.

**The browser shows a certificate warning.** Expected with the default self-signed certificate. See [Finish the HTTPS certificate setup](#7-finish-the-https-certificate-setup).

**The load balancer returns 502.** For a few minutes after a deployment, that is normal while the load balancer registers the pods and runs health checks. If it persists, check `kubectl get pods -n fabricate` and the backend health: `kubectl describe ingress -n fabricate`.

**The load balancer returns 403 or 404, or requests are rejected.** `FABRICATE_HOST` must exactly match the domain you browse to (no `https://`, no trailing slash). The pod logs show `Blocked hosts: <host>` when it doesn't. Fix it in `values.yaml` and run `terraform apply`.

**There is no load balancer address.** Terraform waits up to `wait_for_ingress_timeout` (default 900 s). Check `kubectl describe ingress -n fabricate`.

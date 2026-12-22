# Deploying on GCP GKE

> **Before you start:** review the [Requirements](README.md#requirements) and the [Fabricate Requirements](README.md#fabricate-requirements).
>
> [← Back to the main README](README.md)

## 1. Authenticate and choose the project

```bash
gcloud auth application-default login
gcloud services enable container.googleapis.com --project <project-id>
```

On Google Cloud Platform (GCP), PostgreSQL and Redis run **in the cluster** (StatefulSets with PVCs). There is no managed database.

Google Kubernetes Engine (GKE) Standard with Ubuntu nodes is required, because `deno_sandbox` needs Landlock, which is not available on Autopilot / COS.

By default, the node pools are Arm (`t2a-standard-*`). The chart tolerates the `kubernetes.io/arch=arm64` taint.

GKE-only settings are in [terraform/gcp/variables.tf](terraform/gcp/variables.tf).

## 2. Copy the Terraform variables template

```bash
cp terraform/gcp.tfvars.example terraform/terraform.tfvars
```

In `terraform.tfvars`, set your project, region, and cluster name:

```hcl
cloud      = "gcp"
project_id = "your-gcp-project-id"
region     = "us-central1"
cluster    = "fabricate-gke"
```

You don't need to set database or Redis values. Terraform generates and wires them for you.

On GCP, the following AWS-only options have no effect: `enable_alb`, `enable_https`, `https_cert_arn`, `enable_rds`, `enable_elasticache`, `enable_bedrock`, `enable_ses`, `ses_email`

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

This:

1. Provisions the GKE cluster.
2. Installs the Helm chart.
3. Waits up to `wait_for_ingress_timeout` (default 900 s) for the load balancer.
4. Prints the load balancer as `fabricate_ingress_address`.

```
Outputs:

fabricate_ingress_address   = "203.0.113.10"
```

Terraform then checks that the workloads are ready.

- If a pod is stuck on an image pull or container error, it fails right away, and prints the pod status and warning events.
- Otherwise, it waits up to `helm_timeout`.

On slow clusters, if the workload times out, raise `helm_timeout`, then re-run `terraform apply`.

Do not run two Terraform commands at once, which causes a state lock.

Connect kubectl and check the pods:

```bash
gcloud container clusters get-credentials fabricate-gke --region us-central1 --project <project-id>
kubectl get pods -n fabricate
```

Sensitive values are hidden in the Terraform outputs.

Print any output later with `terraform output <name>`. To include Secrets, add `-raw`.

Because the Secrets are also in the Terraform state, either protect the state, or use a remote backend with encryption.

## 5. Finish the domain DNS setup

`FABRICATE_HOST` must match the domain you browse to. Otherwise, requests are rejected.

1. In your DNS provider, create an `A` record for your real domain (for example, `fabricate.example.com`) that points at the load balancer IP from `terraform output fabricate_ingress_address`.
2. In `values.yaml`, make sure that `FABRICATE_HOST` is set to that domain.
3. Run `terraform apply`.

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

## 7. Open Fabricate

Open your Fabricate domain. For example, `http://fabricate.example.com`.

You should see the Fabricate setup wizard with the compatibility check.

![Fabricate Setup](.github/assets/setup.png)
![Fabricate Setup Compatibility](.github/assets/compatibility.png)

Continue with the setup in Fabricate to configure the license, telemetry and the first admin account.

## Environment variables that Terraform sets up automatically

On GCP, Terraform sets these values for you (you don't need them in `values.yaml`), and the chart stores them with the rest of the app configuration in the Kubernetes Secret `<app>-<environment>-env` (default `fabricate-prod-env`):

| Keys | Where they come from |
|------|----------------------|
| `SECRET_KEY_BASE` | generated |
| `FABRICATE_DATABASE_HOST`, `_PORT`, `_NAME`, `_USERNAME`, `_PASSWORD` | The in-cluster PostgreSQL that the chart deploys (the password is generated) |
| `FABRICATE_REDIS_URL`, `FABRICATE_REDIS_PASSWORD` | The in-cluster Redis that the chart deploys (the password is generated) |

Everything else comes from `env` in `values.yaml` (for example `FABRICATE_HOST`, `FABRICATE_ADMIN_EMAIL`, and the SMTP settings) or from the chart defaults. To override any value above, or to redeploy the pods (bump `FABRICATE_DEPLOYMENT`), set it in `fabricate_env` in `terraform.tfvars`. That wins over everything else.

List the keys in your cluster (names only), or read one value:

```bash
kubectl get secret -n fabricate fabricate-prod-env -o json | python3 -c 'import json,sys; print("\n".join(sorted(json.load(sys.stdin)["data"])))'
kubectl get secret -n fabricate fabricate-prod-env -o jsonpath='{.data.FABRICATE_REDIS_URL}' | base64 -d
```

## Cheat sheet

Commands that aren't covered in the other sections. Run the `terraform` ones from the `terraform/` folder.

```bash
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

NOTE: Before you upgrade, make sure you have a recent backup of the database, for example a `pg_dump` or a disk snapshot.

## Teardown

To remove everything Terraform created, run from the `terraform/` folder:

```bash
terraform destroy
```

This is permanent. Terraform removes the Helm releases first (with their PVCs and volumes), then the GKE cluster and its disks. There is no managed database to snapshot, so the PostgreSQL and Redis data is lost.

## Troubleshooting

Start here:

```bash
kubectl get nodes,pods,pvc -n fabricate                           # are nodes up, pods Running, PVCs Bound?
kubectl describe pod -n fabricate <pod>                           # Events at the bottom show why a pod fails
kubectl logs -n fabricate deploy/fabricate-prod-web --tail=50     # also -worker; add --previous after a crash
```

**`terraform apply` is stuck on Helm.** The release waits for its pods to become ready. Find out why they aren't (Pending or crashing, see below), or raise `helm_timeout`.

**Pods are `Pending`.**
- *No nodes or pods don't fit:* PostgreSQL and Redis run in the cluster next to web, worker and sidecar. Check `kubectl get nodes` and `kubectl describe pod`, and the node pool settings in [terraform/gcp/variables.tf](terraform/gcp/variables.tf).
- *"didn't match PersistentVolume's node affinity":* web and worker share one data volume. Keep `podColocation` on. `storageClassName` on existing PVCs is immutable: delete the PVCs and let Helm recreate them.
- *Untolerated taints or no arm64 image:* the node pools are Arm by default. The chart tolerations are set in [terraform/gcp/outputs.tf](terraform/gcp/outputs.tf). Check the node taints and extend `tolerations` if needed.

**Containers crash or restart (`CrashLoopBackOff`).** Read the first lines of `kubectl logs -n fabricate <pod> --previous`. A usual cause is `Permission denied` on the data volume: Fabricate runs as a non-root user. The chart sets `volumesSecurity` to handle ownership. Check with `kubectl exec -n fabricate deploy/fabricate-prod-worker -- sh -c 'id; touch /mnt/fabricate/data/.w && echo writable'`.

**The load balancer returns 404, or requests are rejected.** `FABRICATE_HOST` must exactly match the domain you browse to (no `https://`, no trailing slash). Fix it in `values.yaml` and run `terraform apply`.

**There is no load balancer address.** Terraform waits up to `wait_for_ingress_timeout` (default 900 s). Check `kubectl describe ingress -n fabricate`.

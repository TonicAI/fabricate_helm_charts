# Deploying on Amazon EKS

> **Before you start:** review the [Requirements](README.md#requirements) and the [Fabricate Requirements](README.md#fabricate-requirements).
>
> [← Back to the main README](README.md)

## 1. Authenticate and choose the Region

```bash
aws configure                      # or: aws sso login --profile <profile>
aws sts get-caller-identity        # confirm the correct account (avoid the root user)

export AWS_REGION=us-east-1        # must equal region in terraform.tfvars
```

By default, the cluster, Amazon Relational Database Service (Amazon RDS), and Amazon ElastiCache use the account's default VPC, which must exist.

To use a different VPC, in at least two availability zones (AZs), set:

- `vpc_id`
- Optionally, `vpc_subnet_ids`. If you don't set `vpc_subnet_ids`, two subnets in two Amazon EKS-supported AZs are chosen automatically.

**No NAT gateway is created.** Because nodes get IP addresses from the subnets, custom subnets must auto-assign IP addresses and route to an internet gateway.

## 2. Copy the Terraform variables template

```bash
cp terraform/aws.tfvars.example terraform/terraform.tfvars
```

### Set the Region and cluster

In `terraform.tfvars`, if needed, edit the Region and cluster names:

```hcl
cloud   = "aws"
region  = "us-east-1"
cluster = "fabricate-eks"
```

You don't need to set the database, Redis, Amazon S3, or Amazon Bedrock values. Terraform generates and wires them for you.

### Use a non-default VPC

By default, the cluster, Amazon RDS, and Amazon ElastiCache use the account's default VPC, which must exist.

To use a different VPC, in at least two availability zones (AZs), set:

- `vpc_id`
- Optionally, `vpc_subnet_ids`. If you don't set `vpc_subnet_ids`, two subnets in two Amazon EKS-supported AZs are chosen automatically.

**No NAT gateway is created.** Because nodes get IP addresses from the subnets, custom subnets must auto-assign IP addresses and route to an internet gateway.

### Disable Amazon RDS and Amazon ElastiCache

If you don't want to use Amazon RDS and Amazon ElastiCache, set `enable_rds = false` and `enable_elasticache = false` in `terraform.tfvars`. Terraform then deploys PostgreSQL and Redis as pods with Helm into the Amazon EKS cluster.

### Use a different ingress controller

To use a different ingress controller instead of the ALB, set `enable_alb = false`.

## 3. Copy the Helm chart values template

```bash
cp values.example.yaml values.yaml
```

`values.yaml` contains the chart settings. The Helm chart stores all of the provided environment variables and Secrets in Kubernetes Secrets.

During each deployment, it updates configured values. Empty values keep the value that was stored in the Secret by the previous deployment.

### Set the Quay.io pull credentials

To populate the Quay.io pull credentials into Secrets on the first deployment, in `values.yaml`, set the Quay.io pull credentials.

```yaml
registry:
  username: "<username>"
  password: "<password>"
```

After the first deployment succeeds, you can delete the Secret values. Don't commit `values.yaml` or store Secrets in files that you share.

Alternatively, you can put the credentials into the Secrets manually.

### Set the domain and the admin email address

In `values.yaml`, under `env`, set:

- Your Fabricate domain
- The administrator email address

```yaml
env:
  FABRICATE_HOST: "fabricate.example.com"                # The domain you will use. Point its DNS at the ALB (step 5).
  FABRICATE_ADMIN_EMAIL: "admin@fabricate.example.com"   # After sign-up, becomes the administrator.
```

## 4. Provision the cluster and deploy Fabricate

```bash
terraform init -upgrade
terraform plan
terraform apply
```

The first provisioning and deployment takes roughly 20–30 minutes. Amazon EKS, Amazon RDS, and Amazon ElastiCache are the slow parts.

Terraform then waits for the ALB and checks that the workloads become ready.

When the apply succeeds, Terraform prints the output. You need `fabricate_ingress_address`, which is the DNS name of the load balancer (ALB) that serves Fabricate.

```
Outputs:

fabricate_ingress_address   = "k8s-fabricat-fabricat-xxxxxxxxxx-xxxxxxxxxx.us-east-1.elb.amazonaws.com"
```

In this output, sensitive values are hidden.

Print any output later with `terraform output <name>`. For secrets, add `-raw`. For example, `terraform output -raw fabricate_database_password`.

Because the sensitive values are also in the Terraform state, either protect the state, or use a remote backend with encryption.

## 5. Finish the domain DNS setup

To point your domain to the ALB, print the ALB ingress address:

```bash
terraform output fabricate_ingress_address     # the ALB DNS name
```

1. In your DNS provider, create a `CNAME` record for your real domain that points at the ALB DNS name. For example, `fabricate.example.com`.

   For a root (apex) domain, because `CNAME` is not allowed there, use an alias record instead (Route 53 `A` alias to the ALB).
2. Make sure `FABRICATE_HOST` in `values.yaml` matches the domain.
3. Run `terraform apply` again.

If you don't have a real working domain, to quickly test the deployment, set `FABRICATE_HOST` to the ALB ingress address.

For example: `FABRICATE_HOST: "k8s-fabricate-fabricate-123456b-123456.us-east-1.elb.amazonaws.com"`

## 6. Finish the SMTP setup

To finish the initial admin user signup, Fabricate requires a working SMTP server.

Use one of the following options.

### Amazon SES (default)

With `ses_email` set, Terraform:

1. Verifies that address in Amazon SES.
2. Creates an IAM SMTP user.
3. Passes the SES SMTP host and credentials to the app as `FABRICATE_MAIL_*`. `FABRICATE_MAIL_FROM` is `ses_email`.

To finish the setup, after the first apply, AWS emails a verification link to `ses_email`. Click the verification link once. Until then, Amazon SES does not send messages.

New Amazon SES accounts are in the sandbox. Until you request production access in the Amazon SES console, mail can only be sent to verified addresses.

### Organization's SMTP server or mailbox

To disable Amazon SES and set the SMTP server:

1. In `terraform.tfvars`, either:
   1. Set `enable_ses = false`.
   2. Leave `ses_email` empty.
2. In `values.yaml`, under `env`, set:
   1. `FABRICATE_MAIL_ADDRESS`
   2. `FABRICATE_MAIL_PORT`
   3. `FABRICATE_MAIL_USER_NAME`
   4. `FABRICATE_MAIL_PASSWORD`
   5. `FABRICATE_MAIL_FROM`

   In `terraform.tfvars`, in `fabricate_env`, any `FABRICATE_MAIL_*` also overrides the Amazon SES values.
3. Run `terraform apply`.

## 7. Finish the HTTPS certificate setup

Note that if you want to use the self-signed certificate to quickly test the deployment, then you can skip this step.

To serve HTTPS, the ALB uses a self-signed certificate.

To use a trusted certificate for your domain:

1. In AWS Certificate Manager (ACM), in the same Region as the cluster:
   1. Request a public certificate for your domain.
   2. Verify it. Either:
      - Add the validation `CNAME` record that ACM shows to your DNS.
      - Use email.
      - Import your own. Wait until its status is **Issued**.
2. In `terraform.tfvars`, set `https_cert_arn = "arn:aws:acm:<region>:<account-id>:certificate/<id>"`.
3. Run `terraform apply`. The ALB listener switches to your trusted certificate.

To serve plain HTTP only, set `enable_https = false` in `terraform.tfvars`.

## 8. Finish the AI provider setup

### Submit the Anthropic model use case

Amazon Bedrock is configured automatically. In supported AWS Regions, models are enabled by default. However, before their first use, Anthropic models require a one-time use case submission.

1. Open the Amazon Bedrock console.
2. From the Model catalog, select an Anthropic model.
3. If prompted, submit the required use case details.

### Configure a different AI provider

To use another AI provider instead:

1. In `terraform.tfvars`, set `enable_bedrock = false`.
2. In `values.yaml`, under `env`, set its `FABRICATE_*` variables.

## 9. Open Fabricate

Open `https://fabricate.example.com`.

You should see the Fabricate setup wizard.

![Fabricate Setup](.github/assets/setup.png)
![Fabricate Setup Compatibility](.github/assets/compatibility.png)

Continue with the setup in Fabricate to configure the license, telemetry and the first admin account.

## Environment variables that Terraform sets up automatically

On Amazon EKS, Terraform sets these values for you (you don't need them in `values.yaml`), and the chart stores them with the rest of the app configuration in the Kubernetes Secret `<app>-<environment>-env` (default `fabricate-prod-env`):

| Keys | Where they come from |
|------|----------------------|
| `SECRET_KEY_BASE` | generated |
| `FABRICATE_DATABASE_HOST`, `_PORT`, `_NAME`, `_USERNAME`, `_PASSWORD` | Amazon RDS with `enable_rds`, otherwise the in-cluster PostgreSQL the chart deploys (the password is generated either way) |
| `FABRICATE_REDIS_URL`, `FABRICATE_REDIS_PASSWORD` | Amazon ElastiCache with `enable_elasticache` (`rediss://`, TLS with an AUTH token), otherwise the in-cluster Redis the chart deploys (the password is generated either way) |
| `FABRICATE_STORAGE_SERVICE` (`amazon`), `FABRICATE_S3_BUCKET`, `FABRICATE_AWS_REGION` | Amazon S3 bucket created by Terraform; **no keys**, the pods use an IAM role (IRSA) |
| `FABRICATE_BEDROCK_API_KEY`, `FABRICATE_BEDROCK_REGION` | With `enable_bedrock`: Amazon Bedrock API key created by Terraform (valid `bedrock_api_key_age_days`, default 730) and the model prefix derived from the region (`us`, `eu`, `apac`, else `global`; override with `bedrock_inference_prefix`) |
| SMTP: `FABRICATE_MAIL_ADDRESS`, `_PORT`, `_USER_NAME`, `_PASSWORD`, `_FROM` | With `enable_ses` and `ses_email`: the Amazon SES SMTP endpoint, the generated SMTP credentials and `ses_email` as the sender. Otherwise your own SMTP server from `env` in `values.yaml` |
| `FABRICATE_PROTOCOL` | `https` when the ALB HTTPS listener is on (`enable_alb` and `enable_https`), otherwise `http` |
| `FABRICATE_SIDEKIQ_CONCURRENCY`, `FABRICATE_DB_POOL_SIZE` | `10` and `20`, sized for the single node and the small database |

Everything else comes from `env` in `values.yaml` (for example `FABRICATE_HOST`, `FABRICATE_ADMIN_EMAIL` and the SMTP settings when Amazon SES is off) or from the chart defaults. To override any value above, or to redeploy the pods (bump `FABRICATE_DEPLOYMENT`), set it in `fabricate_env` in `terraform.tfvars`; that wins over everything else.

List the keys in your cluster (names only), or read one value:

```bash
kubectl get secret -n fabricate fabricate-prod-env -o json | python3 -c 'import json,sys; print("\n".join(sorted(json.load(sys.stdin)["data"])))'
kubectl get secret -n fabricate fabricate-prod-env -o jsonpath='{.data.FABRICATE_STORAGE_SERVICE}' | base64 -d
```

## Cheat sheet

Commands that aren't covered in the other sections. Run the `terraform` ones from the `terraform/` folder.

```bash
# connect kubectl to the cluster
aws eks update-kubeconfig --region "$AWS_REGION" --name fabricate-eks    # your cluster value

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

NOTE: Before you upgrade, make sure you have a recent backup of the database, for example an Amazon RDS snapshot.

## Teardown

To remove everything Terraform created, run from the `terraform/` folder:

```bash
terraform destroy
```

This is permanent. Terraform removes the Helm releases first (with their PVCs and volumes), then the AWS resources:

- **Amazon RDS:** the database instance is deleted, but a final snapshot named `<cluster>-final-<timestamp>` is kept. Restore from it if you need the data, and delete it when you don't (`aws rds delete-db-snapshot --db-snapshot-identifier <name>`), because snapshots are billed. Automated backups are deleted with the instance. Destroy fails while `rds_deletion_protection` is `true`.
- **Amazon S3:** the Active Storage bucket is emptied and then deleted (`s3_force_destroy = true`, the default). Set it to `false` to make destroy fail while the bucket still holds data.
- **Amazon ElastiCache** has no final snapshot, its data is lost.
- The ALB, the EKS cluster, the IAM roles and users, the SES identity, the Bedrock API key and the CloudWatch log groups are deleted.

## Troubleshooting

Start here:

```bash
kubectl get nodes,pods,pvc -n fabricate                                           # are nodes up, pods Running, PVCs Bound?
kubectl describe pod -n fabricate <pod>                                           # Events at the bottom show why a pod fails
kubectl logs -n fabricate deploy/fabricate-prod-web --tail=50                     # also -worker; add --previous after a crash
aws logs tail /aws/eks/fabricate-eks/application --since 30m --region us-east-1   # same logs in CloudWatch
```

**`terraform apply` is stuck on Helm.** The release waits for its pods to become ready. Find out why they aren't (Pending or crashing, see below).

**Pods are `Pending`.**
- *No nodes:* run `kubectl get nodepool,nodeclaim` and `kubectl describe nodeclass default`. Also check `eks_instance_type` and `eks_nodes_count`.
- *Pods don't fit on the node:* with `enable_rds = false` or `enable_elasticache = false`, PostgreSQL and Redis share the single node with web, worker and sidecar. Raise `eks_instance_type` (and `eks_node_vcpus` to match).
- *"provisioner is not supported" or PVCs `Pending`:* the EBS StorageClass must use `ebs.csi.eks.amazonaws.com`. It can't be changed in place: uninstall the release and apply again.
- *"didn't match PersistentVolume's node affinity":* keep `podColocation` on and use the WaitForFirstConsumer StorageClass (Terraform sets both). `storageClassName` on existing PVCs is immutable: delete the PVCs and let Helm recreate them.
- *Untolerated taints or no arm64 image:* check the node taints and extend `tolerations`. If an image has no arm64 build, remove the `nodeSelector` entries in [terraform/aws/outputs.tf](terraform/aws/outputs.tf).

**Containers crash or restart (`CrashLoopBackOff`).** Read the first lines of `kubectl logs -n fabricate <pod> --previous`, or the `/aws/eks/<cluster>/application` log group in CloudWatch. Usual causes:
- `Not authorized to perform sts:AssumeRoleWithWebIdentity`: the service account name must match the one the IAM role trusts (`<app>-<environment>-sa`). This differs only if you override `serviceAccount.name`, or change `fabricate_app` or `fabricate_environment` without applying.
- Can't reach Amazon RDS or Amazon ElastiCache: they accept traffic only from the EKS cluster security group. Check the security groups and subnets.
- `Permission denied` on the data volume: Fabricate runs as a non-root user. The chart sets `volumesSecurity` to handle ownership. Check with `kubectl exec -n fabricate deploy/fabricate-prod-worker -- sh -c 'id; touch /mnt/fabricate/data/.w && echo writable'`.

**The browser shows a certificate warning.** Expected with the default self-signed certificate. See [Finish the HTTPS certificate setup](#7-finish-the-https-certificate-setup).

**The load balancer returns 502 or 503.**
- Right after a deployment, a few seconds of 502/503 are normal while the ALB registers the new pod.
- If it persists, there is no healthy pod behind the ALB. Check `kubectl get pods -n fabricate`, `kubectl rollout status deploy/fabricate-prod-web -n fabricate` and the ALB target health in the AWS console.

**The load balancer returns 404, or the domain is rejected.** `FABRICATE_HOST` must exactly match the domain you browse to (no `https://`, no trailing slash). Fix it in `values.yaml` and run `terraform apply`.

**There is no load balancer address.** With `enable_alb = false`, the address comes from your own ingress controller. Otherwise, check `kubectl get ingressclass` (the `alb` IngressClass must exist) and `kubectl describe ingress -n fabricate`. The load balancer takes 2–5 minutes.

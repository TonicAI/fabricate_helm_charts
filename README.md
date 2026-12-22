## Tonic Fabricate (Helm + Terraform)

This repository contains a Helm chart that deploys Fabricate (web, worker, PDF sidecar, postgresql - optional, redis - optional), and optional Terraform templates for common cloud providers that provision all the required resources.

Please see [CHANGELOG](CHANGELOG.md) and upgrade instructions before migrating existing instances.

| Cloud Provider (guide) | Resources Terraform creates |
|----------------|----------------------------------|
| **[AWS](README_EKS.md)** | EKS cluster, ALB, RDS, ElastiCache, S3, Bedrock API key, SES, IAM roles, CloudWatch logs |
| **[GCP](README_GKE.md)** | GKE Standard cluster, Cloud SQL (PostgreSQL), Cloud Storage and Redis |

#### Repository layout

```
Chart.yaml, templates/                             Helm chart (the chart root is the repo root)
values.example.yaml                                Chart default values (committed)
README_EKS.md, README_GKE.md                       Step-by-step deployment guides
values.yaml                                        Your local copy of the defaults (gitignored, see below)
terraform/                                         Terraform root module (cluster + Helm releases)
terraform/aws/, terraform/gcp/                     Cloud modules (selected by the `cloud` variable)
terraform/aws.tfvars.example, gcp.tfvars.example   Variables templates
```

## Requirements

- [Terraform](https://developer.hashicorp.com/terraform/install) ≥ 1.15
- [Helm](https://helm.sh/docs/intro/install/) 3.x
- [kubectl](https://kubernetes.io/docs/tasks/tools/) (also used by Terraform to wait for the load balancer)
- [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) (for AWS) or [Google Cloud CLI](https://cloud.google.com/sdk/docs/install) `gcloud` (for GCP)
- Quay pull credentials for the Fabricate images (username and password, provided by the Tonic Sales team)

## Fabricate Requirements
- Minimum: 2 CPU cores (amd64/arm64), 4 GiB RAM, 32 GiB disk space
- Persistent block volume for web and worker containers (EBS on AWS)
- Cluster/Pod SecurityContext policy that allows the `SYS_PTRACE` capability
- Cluster nodes with Linux kernel 6.2+ and Landlock ABI v3 support (on AWS: EKS with EC2 nodes, not Fargate)
- SMTP server for outgoing emails (on AWS Amazon SES)
- AI provider (Anthropic, OpenAI, Amazon Bedrock, Azure AI Foundry, Gemini Enterprise Agent Platform)

## Deployment

Step-by-step guides (Terraform provisions the cluster and deploys the Helm chart):

- [Deploying on Amazon EKS](README_EKS.md)
- [Deploying on GCP GKE](README_GKE.md)

## License

[BSD 3-Clause License](LICENSE).

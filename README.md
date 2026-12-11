# Event Tickets Platform (`ci-rassul-kadyrov-6720`)

> **CSS4005 Cloud Infrastructure Construction — Final Project**  
> Built from `weeebdev-edu/css4005-final-project` · Student ID: `S23070505` · Region: `ap-southeast-2` (`ap-southeast-2a`, `ap-southeast-2b`)

A production-grade, Infrastructure-as-Code cloud platform on **AWS** running the **Event tickets** FastAPI service on **k3s on autoscaled EC2 VMs**, backed by a **self-hosted PostgreSQL 16 primary + streaming replica** in isolated database subnets, **Amazon S3** presigned object storage, **Amazon ECR**, **SSM Parameter Store**, **CloudWatch + Prometheus + Grafana + Fluent Bit**, and **GitHub Actions CI/CD**.

## Personal Variant Summary

| Field | Value |
|---|---|
| `theme` | `Event tickets` (`APP_NAME="Event tickets"`, `/api/tickets` & `/api/items`) |
| `resource_prefix` | `ci-rassul-kadyrov-6720` |
| `vpc_cidr` | `10.44.0.0/16` |
| `traffic_pattern` | `scheduled-peaks` (Target Tracking 65% + Scheduled Scale-Out/In) |
| `rpo` | `15 min` (WAL streaming + 15-min `pg_dump` to S3) |
| `rto` | `4 h` (measured S3 restore: `2 s`; measured DB failover: `28.3 s`) |
| `monthly_budget_usd` | `25` (AWS Budgets alert at 50% / 80% / 100%) |
| `db_engine` | `postgresql` (self-hosted PostgreSQL 16 primary + replica on EC2) |
| `clickhouse_required` | `no` |
| `cluster` | `k3s-on-autoscaled-vms` (1 control-plane + ASG min 2, max 4 across 2 AZs) |
| `hpa_cpu_target` | `50` (%) |
| `password_min_length` | `13` |
| `password_require_symbol` | `yes` |
| `alert_cpu_pct` | `80` (%) |
| `alert_5xx_per_min` | `5` |
| `backup_retention_days` | `30` (DLM EBS snapshots + S3 lifecycle expiration) |

## Architecture

![Architecture Diagram](docs/architecture.png)

- **Networking (`infra/modules/network/`)**: VPC `10.44.0.0/16`, 6 subnets across 2 AZs (`public-a/b`, `app-a/b`, `db-a/b`), single NAT Gateway (`ADR-001`), strict SG-reference chaining (no `0.0.0.0/0` except ALB `80/443`, zero SSH port `22`), and stateless DB Network ACLs.
- **Compute & Kubernetes (`infra/modules/cluster/`, `k8s/`)**: Hardened Ubuntu 24.04 Launch Templates with IMDSv2 enforced, SSM Session Manager access, `k3s` server + ASG agents (`t3.small`), Traefik DaemonSet on `NodePort 30080` behind an HTTPS ALB, `Deployment` with `topologySpreadConstraints`, non-root user (`10001`), `/etc/campus-secrets` (`0400`), and `HPA` (`min=2, max=6, cpu=50%`).
- **Self-Hosted Database (`infra/modules/database/`)**: PostgreSQL 16 primary (`10.44.21.10`) and streaming standby replica (`10.44.22.10`) on `t3.micro` VMs with separate encrypted 10 GB EBS volumes (`/mnt/pgdata`), `credcheck` (`min_length=13`, `min_special=1`), least-privilege roles (`admin`, `app_rw`, `app_ro`), 15-min `pg_dump` to S3, and 30-day DLM snapshots.
- **Observability (`infra/modules/monitoring/`, `k8s/monitoring/`)**: Prometheus, `kube-state-metrics`, Grafana dashboard, Fluent Bit DaemonSet, CloudWatch Agent, 5 CloudWatch Alarms + SNS, CloudWatch Dashboard, and saved CloudWatch Logs Insights `request_id` query.

## Repository Structure

```text
├── app/                     # FastAPI application, S3 presigned URLs, password checker, SQL roles
├── tests/                   # Unit & policy tests (pytest)
├── infra/                   # Modular Terraform IaC (network, storage, security, database, cluster, monitoring)
│   ├── modules/             # Reusable Terraform modules
│   ├── scripts/             # Cloud-init userdata scripts for k3s and PostgreSQL VMs
│   └── terraform.tfvars     # Non-secret personal variant parameters
├── k8s/                     # Kubernetes manifests (Deployment, HPA, Service, Ingress, ConfigMap)
│   └── monitoring/          # Prometheus, kube-state-metrics, Grafana, Fluent Bit
├── scripts/                 # Operational scripts (sync-k8s-secrets.sh, failover-db.sh, restore-test.sh)
├── docs/                    # Architecture diagram, ADRs, and evidence screenshots
│   └── adr/                 # ADR-001 through ADR-004
├── .github/workflows/       # ci.yml, deploy.yml, rollback.yml
└── REPORT.md                # Full project report with operational evidence
```

## How to Deploy & Destroy

```powershell
# 1. Bootstrap encrypted S3 state bucket
powershell -ExecutionPolicy Bypass -File .\infra\bootstrap-state.ps1

# 2. Initialize and provision all 93 AWS resources (~6.7 min)
terraform -chdir=infra init
terraform -chdir=infra apply -auto-approve

# 3. Tear down everything cleanly ($0.00 ongoing cost)
terraform -chdir=infra destroy -auto-approve
```

## Key Operational Drills & Proofs

- **Reproducibility (`destroy → apply`)**: Full `terraform destroy` completed in `656.1s` (`10.9 min`); full `terraform apply` + app build/push/rollout to `/readyz` `200 OK` completed in `588.6s` (`9.8 min`).
- **Rolling Update & Rollback**: `deploy.yml` rolled out with `0` failed requests (`45/45` `200 OK`); `rollback.yml` reverted revision in `30s`.
- **Database Restore & Failover**: S3 `pg_restore` completed in `2s` (RTO `4h`); replica promotion + `Endpoints/campus-db` failover recovered `/readyz` in `28.3s` (RTO `4h`).
- **Security**: `gitleaks`, `trivy image`, `trivy config`, `ruff`, `pytest` (including 20-password policy generation test), and `credcheck` enforced on every PR.

## What I Learned

Designing around a strict `$25/month` budget forced real cloud engineering trade-offs: replacing managed EKS/RDS/Secrets Manager with `k3s` on autoscaled `t3.small` VMs, self-hosted PostgreSQL 16 streaming replication on `t3.micro`, single-NAT egress, and SSM Parameter Store `SecureString` — while preserving multi-AZ resilience, least-privilege IAM, and full reproducibility.

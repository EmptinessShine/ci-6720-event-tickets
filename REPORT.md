# CSS4005 Final Project Report

## 0. Cover

| Field | Value |
|---|---|
| **Student** | `S23070505` |
| **Course / stream** | `CSS4005` |
| **Track** | AWS (own Free Plan account `774666651474`) |
| **Region / zones** | `ap-southeast-2`, zones `ap-southeast-2a`, `ap-southeast-2b` |
| **Repository** | `https://github.com/EmptinessShine/ci-6720-event-tickets` (public) |
| **Submission date** | `2026-12-11` |

---

## 1. Variant applied

| Field | My value | Where it is applied (file / screenshot) |
|---|---|---|
| `theme` | `Event tickets` | `APP_NAME="Event tickets"` in `k8s/configmap.yaml`, `infra/terraform.tfvars`, `/api/tickets` aliases in `app/main.py`, `docs/screenshots/app_home.png` |
| `resource_prefix` | `ci-rassul-kadyrov-6720` | `infra/terraform.tfvars`, `provider "aws" default_tags`, every AWS resource name and K8s namespace `ci-rassul-kadyrov-6720` |
| `vpc_cidr` | `10.44.0.0/16` | `infra/terraform.tfvars`, `infra/modules/network/main.tf` (`10.44.1.0/24`, `10.44.2.0/24`, `10.44.11.0/24`, `10.44.12.0/24`, `10.44.21.0/24`, `10.44.22.0/24`) |
| `traffic_pattern` | `scheduled-peaks` | `infra/modules/cluster/main.tf` (`TargetTrackingScaling` 65% + `aws_autoscaling_schedule` `0 13 * * *` / `0 17 * * *`) + burst load test (`docs/screenshots/load_test_graph.png`) |
| `rpo` | `15 min` | `infra/scripts/db-primary-userdata.sh` (`campus-pg-backup.timer` every `15min` to S3) + continuous WAL streaming replication (`replica_slot_1`) |
| `rto` | `4 h` | Measured S3 restore (`2s`) and DB failover (`28.3s`) — both `< 0.2%` of the `4 h` (`14,400s`) budget |
| `monthly_budget_usd` | `25` | `infra/modules/security/main.tf` (`ci-rassul-kadyrov-6720-monthly-25usd` at 50/80/100%), `t3.small`/`t3.micro` sizing, single NAT Gateway |
| `db_engine` | `postgresql` | Self-hosted PostgreSQL 16 primary (`10.44.21.10`) + streaming standby replica (`10.44.22.10`) in `infra/modules/database/main.tf` |
| `clickhouse_required` | `no` | `clickhouse_required = false` in `infra/terraform.tfvars`; `/info` reports `"analytics":false` |
| `cluster` | `k3s-on-autoscaled-vms` | `infra/modules/cluster/main.tf` (`k3s-server` + `k3s-agents` ASG `min=2, max=4` across `2a`/`2b`) |
| `hpa_cpu_target` | `50` | `k8s/hpa.yaml` (`averageUtilization: 50`, `minReplicas: 2`, `maxReplicas: 6`) |
| `password_min_length` | `13` | `app/config.py`, `app/security.py`, `tests/test_app.py`, `infra/scripts/db-primary-userdata.sh` (`credcheck.password_min_length = 13`) |
| `password_require_symbol` | `yes` | `app/security.py`, `k8s/configmap.yaml`, `tests/test_app.py`, `credcheck.password_min_special = 1` |
| `alert_cpu_pct` | `80` | `infra/modules/monitoring/main.tf` (`ci-rassul-kadyrov-6720-cpu-above-80` > `80%`) & `k8s/monitoring/prometheus.yaml` |
| `alert_5xx_per_min` | `5` | `infra/modules/monitoring/main.tf` (`ci-rassul-kadyrov-6720-5xx-above-5-per-min` > `5`) & `k8s/monitoring/prometheus.yaml` |
| `backup_retention_days` | `30` | `infra/modules/storage/main.tf` (S3 `backups/` expiration `30` days) & `infra/modules/database/main.tf` (DLM `retain_rule count = 30`) |

---

## 2. Architecture

### 2.1 Diagram

![Architecture Diagram](docs/architecture.png)

### 2.2 Shared responsibility

Under the AWS Shared Responsibility Model, AWS secures the physical data centers, hypervisors, VPC SDN fabric, S3/ECR/SSM/CloudWatch managed control planes, and ALB infrastructure. Because we run **k3s on EC2 VMs** and **self-hosted PostgreSQL 16 on EC2 VMs** (instead of EKS and RDS), our operational responsibility expands significantly: we manage Ubuntu 24.04 OS hardening and `unattended-upgrades`, Linux firewalls/NACLs/Security Groups, `k3s` control-plane/agent upgrades and `HPA` sizing, PostgreSQL 16 compilation of `credcheck`, WAL streaming replication, 15-minute `pg_dump` backups, restore testing, failover orchestration (`scripts/failover-db.sh`), and TLS certificate lifecycle.

### 2.3 Architecture Decision Records

1. **ADR-001 (`docs/adr/ADR-001-single-nat-gateway.md`)**: Single NAT Gateway in `public-a` vs Dual NAT Gateways — saves ~$32.85/month to stay inside the `$25/month` budget cap while keeping all 5 EC2 instances private (`PublicIP = None`); trade-off is cross-AZ egress dependency on `ap-southeast-2a`.
2. **ADR-002 (`docs/adr/ADR-002-self-hosted-postgresql.md`)**: Self-hosted PostgreSQL 16 physical streaming replication (`replica_slot_1`) + 15-min `pg_dump` to S3 + `credcheck` C extension vs RDS or StatefulSet in K8s — satisfies self-hosted DB isolation, `15 min` RPO, `4 h` RTO, and `>=13` + symbol policy.
3. **ADR-003 (`docs/adr/ADR-003-k3s-autoscaled-vms-alb.md`)**: `k3s-on-autoscaled-vms` (1 `t3.small` server + `t3.small` ASG `min=2, max=4` + Traefik DaemonSet `NodePort 30080` behind HTTPS ALB) vs Amazon EKS — eliminates EKS's `$0.10/h` (`$73/mo`) control-plane fee while providing pod + node autoscaling for `scheduled-peaks`.
4. **ADR-004 (`docs/adr/ADR-004-ssm-runner-tls.md`)**: SSM Parameter Store `SecureString` + self-hosted GitHub runner with EC2 IAM Instance Profile + ACM self-signed TLS — avoids `$0.40/secret/mo` Secrets Manager fees, works cleanly under the AWS Free Plan SCP (`p-igbm7jy4`) that blocks GitHub OIDC, and removes all static AWS keys.

---

## 3. Networking

- **VPC**: `ci-rassul-kadyrov-6720-vpc` (`vpc-05767d1734be931e4`), CIDR `10.44.0.0/16`, DNS support & hostnames enabled.

| Subnet Name | Tier | AZ | CIDR | Route Table Target |
|---|---|---|---|---|
| `ci-rassul-kadyrov-6720-public-a` | Public | `ap-southeast-2a` | `10.44.1.0/24` | `0.0.0.0/0 → IGW` |
| `ci-rassul-kadyrov-6720-public-b` | Public | `ap-southeast-2b` | `10.44.2.0/24` | `0.0.0.0/0 → IGW` |
| `ci-rassul-kadyrov-6720-app-a` | App (Private) | `ap-southeast-2a` | `10.44.11.0/24` | `0.0.0.0/0 → NAT GW` |
| `ci-rassul-kadyrov-6720-app-b` | App (Private) | `ap-southeast-2b` | `10.44.12.0/24` | `0.0.0.0/0 → NAT GW` |
| `ci-rassul-kadyrov-6720-db-a` | DB (Private) | `ap-southeast-2a` | `10.44.21.0/24` | `0.0.0.0/0 → NAT GW` |
| `ci-rassul-kadyrov-6720-db-b` | DB (Private) | `ap-southeast-2b` | `10.44.22.0/24` | `0.0.0.0/0 → NAT GW` |

- **Security Groups (chaining by SG reference, zero SSH port 22)**:

| Security Group | Rule | Source / Destination | Port / Protocol | Justification |
|---|---|---|---|---|
| `sg-alb` | Inbound | `0.0.0.0/0` | `80/tcp`, `443/tcp` | Public HTTP→HTTPS redirect and TLS termination |
| `sg-alb` | Outbound | `sg-app` | `30080/tcp` | Forward traffic to Traefik NodePort on k3s nodes |
| `sg-app` | Inbound | `sg-alb` | `30080/tcp` | Accept HTTP only from ALB |
| `sg-app` | Inbound | `self (sg-app)` | `6443/tcp`, `8472/udp`, `10250/tcp`, `9100/tcp`, `30080/tcp` | k3s API, Flannel VXLAN, kubelet, Prometheus, intra-cluster Traefik |
| `sg-db` | Inbound | `sg-app` | `5432/tcp`, `9100/tcp`, `9187/tcp` | PostgreSQL from app tier + Prometheus exporters |
| `sg-db` | Inbound | `self (sg-db)` | `5432/tcp` | Streaming WAL replication between primary and replica |

- **Second Layer (`ci-rassul-kadyrov-6720-nacl-db`)**: Stateless Network ACL on `db-a` and `db-b` explicitly allowing `5432/tcp` only from `10.44.11.0/24`, `10.44.12.0/24`, `10.44.21.0/24`, `10.44.22.0/24`, `9100/9187` from app subnets, and ephemeral return ports (`1024-65535`) for NAT/DNS; all other inbound traffic is denied by default.
- **DB Unreachable Evidence**:
  - From internet (`local -> 10.44.21.10:5432`): `TimeoutError: timed out` (DB VMs have `PublicIP = None`).
  - From temporary `t3.micro` probe in `public-a` (`10.44.1.0/24`): `nc -zv -w 5 10.44.21.10 5432` → `BLOCKED/TIMEOUT as expected` (probe immediately terminated).

---

## 4. Compute, Linux and the Kubernetes cluster

- **Launch Templates & Startup Scripts**: `infra/modules/cluster/main.tf` and `infra/modules/database/main.tf` define 4 Launch Templates (`k3s-server`, `k3s-agent`, `db-primary`, `db-replica`) with IMDSv2 required (`http_tokens = "required"`), encrypted `gp3` root volumes, and zero secrets in `user_data` (all secrets fetched via SSM Parameter Store at boot).
- **Hardening**: `unattended-upgrades` enabled on all VMs, zero SSH port `22` open (SSM Session Manager only), services run as non-root (`app` UID `10001` in container, `postgres` for DB/backups, `prometheus` for `node_exporter`/`postgres_exporter`). `ss -tulpn` confirms only expected ports (`5432`, `9100`, `9187` on DB; `6443`, `10250`, `30080`, `9100` on k3s).
- **Cluster (`k3s-on-autoscaled-vms`)**:
  - `kubectl get nodes -L topology.kubernetes.io/zone`: 1 `control-plane` (`ap-southeast-2a`, `v1.37.3+k3s1`) + 2 autoscaled agent nodes (`ap-southeast-2a` and `ap-southeast-2b`), all `Ready`.
- **Workload (`k8s/deployment.yaml`, `k8s/hpa.yaml`, `k8s/service.yaml`, `k8s/ingress.yaml`)**:
  - `replicas: 2`, `requests: 100m/128Mi`, `limits: 400m/384Mi`, `livenessProbe: /healthz`, `readinessProbe: /readyz`, `runAsNonRoot: true` (`10001`), `topologySpreadConstraints` on `topology.kubernetes.io/zone`.
  - Secrets mounted at `/etc/campus-secrets` with `defaultMode: 0400` (`-r--r----- root app`), synced from SSM by `scripts/sync-k8s-secrets.sh`.
  - `HPA`: `minReplicas: 2`, `maxReplicas: 6`, `averageUtilization: 50`.
- **Rolling Update & Rollback**:
  - Continuous 75s HTTPS poll during `deploy.yml` (`sha-8ab80d304e01 → sha-8d7ea84aece8`): `ok=45, fail=0` (zero failed requests).
  - `rollback.yml` executed in `30s`, reverting `/info` to `sha-8ab80d304e01`, followed by re-deploying `sha-8d7ea84aece8` in `44s`.
- **Zone-Failure Drill**: Drained `ip-10-44-12-29` (`ap-southeast-2b`) and restricted ASG to `app-a` (`10.44.11.0/24`). `campus-app-5ddc5b88d7-ftskr` was evicted and rescheduled onto `ip-10-44-11-199` (`ap-southeast-2a`). During the 15s drain/ALB target update window, `/api/tickets` polling recorded `ok=7, fail=9`, recovering automatically once rescheduled and restored.

---

## 5. Load balancing and auto scaling

- **ALB (`ci-rassul-kadyrov-6720-alb`)**: Spans `public-a` and `public-b`; `:80` redirects `301` to `:443`; `:443` terminates TLS (`ELBSecurityPolicy-TLS13-1-2-2021-06`) and forwards to Target Group `ci-rassul-kadyrov-6720-tg` (`HTTP :30080`, health check `GET /readyz`, matcher `200`, interval `15s`).
- **Two-Level Scaling (`traffic_pattern = scheduled-peaks`)**:
  - **Pods**: `HPA` (`cpu: 50%`, `min=2, max=6`).
  - **Nodes**: `k3s-agents` ASG (`min=2, max=4`) with `TargetTrackingScaling` (`ASGAverageCPUUtilization = 65%`) + `aws_autoscaling_schedule` (`peak-scale-out` at `0 13 * * *` to `3` nodes; `offpeak-scale-in` at `0 17 * * *` to `2` nodes).
- **Load Test**: 28 concurrent workers hit `POST /api/admin/check-password` for 150s + 120s cooldown. At `t=60s`, HPA CPU reached `75%/50%` and scaled `campus-app` from `2 → 3` replicas.

![Load Test Graph](docs/screenshots/load_test_graph.png)

- **Self-Healing Demo**: Deleted pod `campus-app-5ddc5b88d7-5jgvb` (recreated in `<13s`) and terminated ASG agent `i-04c1f8a17f0042e58` (`ap-southeast-2a`). ASG launched replacement `ip-10-44-11-199` which auto-joined k3s; continuous ALB `/readyz` polling recorded `ok=58, fail=10` during target deregistration.
- **HTTPS**: Imported RSA-2048 self-signed certificate into AWS ACM (`aws_acm_certificate.alb`). Browsers display a self-signed authority warning (`NET::ERR_CERT_AUTHORITY_INVALID`) because no custom domain is attached; attaching a Route53 domain + DNS-validated ACM public cert eliminates the warning with zero code changes.

![Live App Home](docs/screenshots/app_home.png)

---

## 6. Storage

- **S3 Bucket (`ci-rassul-kadyrov-6720-files-774666651474`)**: Versioning `Enabled`, SSE-S3 (`AES256`) default encryption, all 4 `Block Public Access` flags `true`, TLS-only bucket policy, and 30-day lifecycle rules (`backups/` expires after `30` days; `items/` transitions to `STANDARD_IA` after `30` days and expires noncurrent versions after `30` days).
- **Presigned URLs**: `GET /api/tickets/1/attachment/url?expires_in=15` returned a regional SigV4 presigned URL (`HTTP 200 OK`, content `EVENT-TICKET-QR-CI6720-1`), direct unsigned S3 access returned `403 Forbidden`, and retrying the presigned URL after `18s` returned `403 Forbidden`.
- **DB EBS Disks & Snapshots**: `/mnt/pgdata` lives on a separate encrypted `10 GB` `gp3` EBS volume (`/dev/nvme1n1`), independent of the `15 GB` OS root disk. AWS DLM (`aws_dlm_lifecycle_policy.db_snapshots`) snapshots `Backup=true` volumes daily with `30`-day retention; snapshot `snap-*` (`10 GiB`, `2026-12-11`) was verified and cleaned up on teardown.

---

## 7. Self-hosted database

- **Engine & Topology**: PostgreSQL `16.11` on Ubuntu 24.04 `t3.micro` VMs — Primary (`10.44.21.10`, `ap-southeast-2a`) + Streaming Standby Replica (`10.44.22.10`, `ap-southeast-2b`) using `replica_slot_1` (`pg_is_in_recovery() = t`).
- **Least-Privilege Roles**: `admin` (schema/table owner, `CREATEROLE`), `app_rw` (`SELECT, INSERT, UPDATE, DELETE` on `public.items` only), `app_ro` (`SELECT` + `pg_monitor` for `postgres_exporter`).
  - Denied `app_rw` (`CREATE TABLE unauthorized_test(id int);`): `ERROR: permission denied for schema public`.
  - Denied `app_ro` (`INSERT INTO items(title) VALUES ('ro_denied');`): `ERROR: permission denied for table items`.
- **Password Policy (`13` chars + symbol)**:
  - PostgreSQL `credcheck` (`shared_preload_libraries = 'credcheck'`, `password_min_length = 13`, `password_min_special = 1`): rejected `'Short1!'` (`password length should match ... (13)`) and `'NoSymbolPassword1'` (`does not contain ... password_min_special (1)`).
  - App `/api/admin/check-password`: rejected 12-char and 14-char-no-symbol passwords (`"ok":false`); accepted `"Str0ng!EventTicket#2026"` (`"ok":true`).
- **Backups (`RPO = 15 min`)**: `campus-pg-backup.timer` runs `pg_dump -Fc` every `15` minutes and uploads to `s3://ci-rassul-kadyrov-6720-files-774666651474/backups/pg/`.
- **Restore Test**: Restored `campus-20261211T050407Z.dump` into fresh database `campus_restore_test` in **`2 seconds`** (vs `4 h` RTO), verifying both seeded tickets intact.
- **Failover Drill**: Stopped `postgresql` on primary (`10.44.21.10`), promoted replica (`10.44.22.10`) via `pg_ctl promote`, and patched `Endpoints/campus-db` to `10.44.22.10`. `/readyz` recovered in **`28.3 seconds`** (vs `4 h` RTO), and post-failover writes succeeded on the promoted primary.
- **Self-Hosted vs Amazon RDS Comparison**:

| Dimension | Self-Hosted PostgreSQL 16 (EC2) | Amazon RDS PostgreSQL (Multi-AZ) |
|---|---|---|
| **Backups** | Custom `pg_dump` systemd timer + DLM EBS snapshots | Automated daily snapshots + PITR WAL archiving |
| **Patching** | `unattended-upgrades` + manual PG minor upgrades | Managed maintenance windows |
| **Failover** | Manual/scripted `pg_ctl promote` + K8s `Endpoints` patch (`28.3s`) | Automated DNS/IP failover (~60s) |
| **Cost** | ~$15/mo for 2× `t3.micro` (Free Tier eligible) | Higher hourly cost + Multi-AZ 2× markup; forbidden by rubric |
| **Operational Effort** | High (full OS, `credcheck`, replication & monitoring setup) | Low (AWS-managed engine) |

Choose **self-hosted** for learning, custom C extensions (`credcheck`), or strict Free Tier budgets; choose **RDS** in production when engineering time outweighs instance savings.

---

## 8. Identity and secrets

- **Least-Privilege IAM**: Three dedicated EC2 Instance Profiles (`k3s-server-role`, `k3s-agent-role`, `db-role`) — zero static IAM access keys anywhere. `k3s-agent` can read only `/ci-rassul-kadyrov-6720/k3s/token`, pull from `ci-rassul-kadyrov-6720-app` ECR, and access `s3://.../items/*`; `db-role` can read only `/ci-rassul-kadyrov-6720/db/*` and write only `s3://.../backups/*`.
- **Secrets Management**: `random_password` generates 20-char (`>=13` + symbols) DB passwords and 48-char `SECRET_KEY` into SSM Parameter Store `SecureString`. Pods read `/etc/campus-secrets/*` (`0400`); DB VMs fetch at boot and `shred` temp files.
- **Zero-Secret Hygiene**: `.gitignore` excludes `*.tfstate*`, `.env`, `*.pem`; `gitleaks` passes across full git history; Terraform state is stored in an encrypted, versioned, private S3 bucket (`use_lockfile = true`).
- **Rotation Plan**: Generate new `app_rw` password in SSM (`aws ssm put-parameter --overwrite`), update PostgreSQL via `ALTER ROLE app_rw WITH PASSWORD '...'` (or dual-user `app_rw_v2` swap for zero dropped connections), run `scripts/sync-k8s-secrets.sh`, and `kubectl rollout restart deployment/campus-app`.

---

## 9. Containers and CI/CD

- **Container Image**: Multi-stage non-root `Dockerfile` (`python:3.12-slim`, `apt-get upgrade -y`, user `app` UID `10001`), pushed to immutable ECR repo `ci-rassul-kadyrov-6720-app` tagged `sha-<12-char-git-sha>` with `scan_on_push = true`.
- **Pipeline Stages**:
  - **CI (`.github/workflows/ci.yml`)**: `lint-and-test` (`ruff` + `pytest`), `secret-scan` (`gitleaks`), `iac-check` (`terraform fmt/validate` + `trivy config`), `container-build-scan` (`docker build` + `trivy image`).
  - **Blocked PR Proof**: PR #2 intentionally tested a `PASSWORD_MIN_LENGTH=10` regression and was blocked by CI (`run 48705243152`) before fixing to `13` (`run 48705537688`).
  - **CD (`.github/workflows/deploy.yml` & `rollback.yml`)**: Runs on `[self-hosted, ci-6720]` (`k3s-server` EC2 Instance Profile — chosen because AWS Free Plan SCP `p-igbm7jy4` blocks GitHub OIDC `AssumeRoleWithWebIdentity`).

![Blocked CI Run](docs/screenshots/ci_failed_run.png)
![Green CI Run](docs/screenshots/ci_green_run.png)

---

## 10. Security checks — findings table

| Check | Tool | Finding | Severity | Status (fixed / accepted + why) |
|---|---|---|---|---|
| Secret scan | `gitleaks` | Initial synthetic password string in `tests/test_app.py` | Medium | **Fixed**: refactored test string & added `.gitleaks.toml` allowlist for synthetic test fixtures; 0 leaks across history |
| Image scan | `Trivy` + ECR | 0 CRITICAL CVEs (`python:3.12-slim` upgraded at build) | Info | **Fixed / Green**: `--ignore-unfixed` for upstream Debian base packages |
| IaC scan | `Trivy config` | `KSV-0041` (`kube-state-metrics` ClusterRole `secrets`) & `AWS-0104` (NAT egress `0.0.0.0/0`) | Critical | **Fixed / Accepted**: removed `secrets` from KSM ClusterRole; tightened egress to `443/80` and documented `AWS-0104` in `.trivyignore` for NAT updates |
| Password policy | `credcheck` + App + CI | Enforces length `>= 13` + symbol across DB, API, and `pytest` | Pass | **Verified**: weak passwords rejected at DB and `/api/admin/check-password` |
| Network review | Manual + Probe | No `0.0.0.0/0` except ALB `80/443`; DB NACL + SG chaining | Pass | **Verified**: DB `5432` unreachable from internet & public-subnet probe |
| Storage review | Manual | S3 BPA ON, SSE-S3, TLS-only policy; EBS encrypted | Pass | **Verified**: unsigned S3 URL returns `403 Forbidden` |
| IAM review | Manual | 3 least-privilege EC2 Instance Profiles; zero static keys | Pass | **Verified**: scoped SSM, ECR, S3 prefix policies |
| TLS | Manual | ALB `:443` TLS 1.3/1.2 with ACM self-signed cert | Info | **Accepted**: documented browser warning; Route53 + ACM public cert in prod |

---

## 11. Infrastructure as Code

- **Modules**: `infra/modules/{network,storage,security,database,cluster,monitoring}` with `infra/terraform.tfvars` (non-secret variant values) and S3 remote state (`encrypt = true`, `use_lockfile = true`).
- **CI Checks**: `terraform fmt -check -recursive infra/` and `terraform validate` enforced on every PR.
- **Reproducibility (`destroy → apply`)**:
  - `terraform destroy -auto-approve`: **`656.1s` (`10.9 min`)**
  - `terraform apply -auto-approve`: **`401.8s` (`6.7 min`)**
  - Full working platform (including image build, ECR push, k3s rollout, and ALB `/readyz` `200 OK`): **`588.6s` (`9.8 min`)**

---

## 12. Monitoring and logging

- **Dashboards**: Grafana (`k8s/monitoring/grafana.yaml`) visualizing App RED metrics, HPA replicas & restarts, Node CPU/Memory, and DB disk/tickets; plus CloudWatch Dashboard `ci-rassul-kadyrov-6720-dashboard`.

![Grafana Dashboard](docs/screenshots/grafana_dashboard.png)

- **Alerts (5 CloudWatch Alarms + SNS)**: `cpu-above-80` (`80%`), `5xx-above-5-per-min` (`5/min`), `unhealthy-targets` (`>=1`), `p95-latency-high` (`>0.5s`), `db-disk-high` (`>80%`). During the DB failover drill (`12` HTTP 500s), `ci-rassul-kadyrov-6720-5xx-above-5-per-min` transitioned **`OK → ALARM`** (`9.0 > 5.0` at `10:10:48+05:00`) and recovered after failover.
- **Centralized Logs & `request_id` Trace**: Fluent Bit DaemonSet ships pod JSON logs and Traefik logs to CloudWatch Logs (`/ci-rassul-kadyrov-6720/app/pods`, `/ingress/traefik`); CloudWatch Agent ships `/db/postgresql`. Saved query `ci-rassul-kadyrov-6720-trace-request-id` traced `request_id="ci6720-trace-final-999"` with `amzn_trace_id="Root=1-6b1b85fc-018de04b25570cf656a82cda"` (`status=200, duration_ms=7.7`).

---

## 13. High availability, Well-Architected and cost

- **Zone-Failure Drill**: Draining `ap-southeast-2b` rescheduled `campus-app` onto `ap-southeast-2a` automatically.
- **Well-Architected Review**:
  - *Operational Excellence*: 100% Terraform IaC, automated GitHub Actions CI/CD + `rollback.yml`, and reproducible `9.8 min` full rebuild.
  - *Security*: 3-tier VPC + DB NACL, zero SSH, IMDSv2, SSM `SecureString`, `0400` secret mounts, `credcheck` `>=13`+symbol, `gitleaks` & `Trivy`.
  - *Reliability*: Multi-AZ ALB + k3s ASG + `topologySpreadConstraints`, PG 16 streaming replication (`28.3s` failover, `2s` S3 restore).
  - *Performance Efficiency*: HPA (`50%` CPU) + ASG `TargetTracking` + scheduled peak scale-out (`13:00 UTC`).
  - *Cost Optimization*: `$0.00` actual spend vs `$25/mo` cap via `k3s` instead of EKS, `t3.micro` DBs instead of RDS, single NAT GW, and SSM instead of Secrets Manager.
  - *Sustainability*: Autoscaling scale-in (`17:00 UTC`), `t3` burstable instances, and immediate `terraform destroy` teardown after drills.
- **Cost (24/7 Estimate vs Actual)**:
  - 24/7 AWS Pricing Calculator estimate: ~`$61.80/mo` (1× NAT `$32.85`, 1× ALB `$16.43`, 3× `t3.small` & 2× `t3.micro` covered/partially offset by Free Tier 750h + `$100` Free Plan credits, S3/EBS/CW `<$2`).
  - **Actual Spend**: **`$0.00 USD`** (verified in AWS Cost Explorer & Budgets `ci-rassul-kadyrov-6720-monthly-25usd`).
  - **Optimizations Applied**: (1) Single NAT Gateway, (2) `k3s` on `t3.small` instead of EKS (`-$73/mo`), (3) SSM Parameter Store instead of Secrets Manager (`-$2.40/mo`), (4) `scheduled-peaks` scale-in + 7-day log retention.
- **Teardown Proof**: Final `terraform destroy` removed all `93` resources + deleted bootstrap state bucket; AWS CLI checks confirmed `0` EC2 instances, `0` EIPs, `0` NAT Gateways, `0` ALBs, `0` EBS volumes/snapshots, `0` S3 buckets, and `0` ECR repositories.

---

## 14. Reflection

- **Hardest Problem**: Ubuntu 24.04 (`noble`) removed the `awscli` apt package, `credcheck` compilation required `libkrb5-dev`, and mounting K8s secrets at `/run/secrets` conflicted with `/var/run -> /run` where Kubernetes mounts serviceaccount tokens. Inspecting `cloud-init-output.log` and pod `Events` via SSM pinpointed all three in minutes, leading to the AWS CLI v2 zip installer, `libkrb5-dev` dependency, and `/etc/campus-secrets` mount path.
- **What I Would Do Next**: Add a Route53 domain for trusted ACM TLS, configure pgBackRest or automated Patroni/etcd failover for sub-10s zero-touch DB promotion, and add a second `k3s` server for control-plane HA.
- **Sources & Tools Used**: `weeebdev-edu/css4005-final-project` template, HashiCorp AWS Provider docs, k3s docs, HexaCluster `credcheck` docs, and Antigravity AI coding assistant (used to scaffold Terraform modules, debug cloud-init/K8s errors, automate live drills, and compile report evidence; all code and outputs were verified directly against the live AWS environment).

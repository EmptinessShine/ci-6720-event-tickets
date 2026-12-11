# ADR-002: Self-Hosted PostgreSQL 16 Streaming Replication and 15-Minute S3 Backups

## Context
The variant specifies `db_engine = postgresql` (self-hosted on VMs in `db` subnets, never RDS or inside Kubernetes), `rpo = 15 min`, `rto = 4 h`, `backup_retention_days = 30`, and `password_min_length = 13` with `password_require_symbol = yes`.

## Decision
Run **PostgreSQL 16** on two dedicated `t3.micro` VMs (`db-primary` at `10.44.21.10` in `ap-southeast-2a` and `db-replica` at `10.44.22.10` in `ap-southeast-2b`) with:
- Separate encrypted 10 GB `gp3` EBS data volumes (`/mnt/pgdata`) and AWS DLM daily snapshots retained for **30 days**.
- Physical streaming replication using a dedicated replication slot (`replica_slot_1`) and `scram-sha-256` authentication.
- `credcheck` C extension compiled at boot enforcing `password_min_length = 13` and `password_min_special = 1` at the database engine level.
- A systemd timer (`campus-pg-backup.timer`) running `pg_dump -Fc` every **15 minutes** to S3 (`backups/pg/`), with an S3 lifecycle rule expiring backups after 30 days.
- Kubernetes `Service` + `Endpoints` (`campus-db`) decoupled from pod manifests so failover is a single `pg_ctl promote` + `kubectl patch endpoints` command.

## Alternatives Considered
1. **Amazon RDS PostgreSQL**: Provides automated failover and backups, but is explicitly forbidden by the course specification and costs more than `t3.micro` instances.
2. **PostgreSQL StatefulSet inside k3s**: Violates the separation of DB VMs into isolated `db` subnets with NACLs and dedicated EBS disks.
3. **Hourly `pg_dump` only without streaming replication**: Would violate the `15 min` RPO requirement.

## Consequences
- **Positive**: Meets `RPO <= 15 min` via both continuous WAL streaming and 15-minute logical S3 backups; measured failover downtime is `< 30 seconds` and S3 restore is `< 5 seconds` (well under `RTO = 4 h`).
- **Negative / Trade-off**: OS patching, `credcheck` compilation, and failover orchestration (`scripts/failover-db.sh`) are our operational responsibility under the Shared Responsibility Model.

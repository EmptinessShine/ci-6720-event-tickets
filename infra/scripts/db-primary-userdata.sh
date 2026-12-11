#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

# 1. Harden Linux & install packages
apt-get update -y
apt-get install -y --no-install-recommends \
  unzip postgresql-16 postgresql-server-dev-16 libkrb5-dev git build-essential \
  ca-certificates curl jq unattended-upgrades netcat-openbsd

if ! command -v aws >/dev/null 2>&1; then
  curl -sfL https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip -o /tmp/awscliv2.zip
  unzip -q /tmp/awscliv2.zip -d /tmp && /tmp/aws/install && rm -rf /tmp/aws /tmp/awscliv2.zip
fi

dpkg-reconfigure -f noninteractive unattended-upgrades || true

# 2. Wait for and mount secondary EBS data volume (/mnt/pgdata)
DATA_DEV=""
for _ in $(seq 1 30); do
  CAND=$(lsblk -dn -o NAME,TYPE | awk '$2=="disk"{print $1}' | grep -vE '^(nvme0n1|xvda|sda)$' | head -n1 || true)
  if [ -n "$CAND" ] && [ -b "/dev/$CAND" ]; then
    DATA_DEV="/dev/$CAND"
    break
  fi
  sleep 2
done
[ -n "$DATA_DEV" ] || { echo "Secondary EBS disk not found"; exit 1; }

if ! blkid "$DATA_DEV" >/dev/null 2>&1; then
  mkfs.ext4 -F "$DATA_DEV"
fi
mkdir -p /mnt/pgdata
UUID=$(blkid -s UUID -o value "$DATA_DEV")
grep -q "$UUID" /etc/fstab || echo "UUID=$UUID /mnt/pgdata ext4 defaults,nofail 0 2" >> /etc/fstab
mount -a

# 3. Build & install credcheck extension for PostgreSQL 16
cd /tmp
git clone --depth 1 https://github.com/HexaCluster/credcheck.git
make -C /tmp/credcheck
make -C /tmp/credcheck install
rm -rf /tmp/credcheck

# 4. Move PostgreSQL data directory to /mnt/pgdata
systemctl stop postgresql
sleep 2
rm -f /var/lib/postgresql/16/main/postmaster.pid
if [ ! -d /mnt/pgdata/16/main ]; then
  mkdir -p /mnt/pgdata/16
  cp -a /var/lib/postgresql/16/main /mnt/pgdata/16/main
fi
chown -R postgres:postgres /mnt/pgdata
chmod 0700 /mnt/pgdata/16/main

PG_CONF="/etc/postgresql/16/main/postgresql.conf"
PG_HBA="/etc/postgresql/16/main/pg_hba.conf"

sed -i "s|^data_directory = .*|data_directory = '/mnt/pgdata/16/main'|" "$PG_CONF"
sed -i "s|^#listen_addresses = .*|listen_addresses = '*'|" "$PG_CONF"
sed -i "s|^#password_encryption = .*|password_encryption = scram-sha-256|" "$PG_CONF"

cat >> "$PG_CONF" <<'EOF'
shared_preload_libraries = 'credcheck'
wal_level = replica
max_wal_senders = 10
max_replication_slots = 10
hot_standby = on
logging_collector = on
log_directory = '/var/log/postgresql'
log_filename = 'postgresql.log'
EOF

cat >> "$PG_HBA" <<EOF
host    all             all             ${app_cidr}        scram-sha-256
host    replication     replicator      ${replica_cidr}    scram-sha-256
EOF

systemctl start postgresql

# 5. Fetch passwords from SSM at boot (mode 0400 temp files, shredded after use)
umask 0377
ADMIN_PW=$(aws ssm get-parameter --region "${aws_region}" --name "/${resource_prefix}/db/admin_password" --with-decryption --query "Parameter.Value" --output text)
RW_PW=$(aws ssm get-parameter --region "${aws_region}" --name "/${resource_prefix}/db/app_rw_password" --with-decryption --query "Parameter.Value" --output text)
RO_PW=$(aws ssm get-parameter --region "${aws_region}" --name "/${resource_prefix}/db/app_ro_password" --with-decryption --query "Parameter.Value" --output text)
REPL_PW=$(aws ssm get-parameter --region "${aws_region}" --name "/${resource_prefix}/db/repl_password" --with-decryption --query "Parameter.Value" --output text)

cat > /tmp/init_db.sql <<EOF
SELECT 'CREATE DATABASE campus' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'campus')\gexec
\connect campus
CREATE EXTENSION IF NOT EXISTS credcheck;
ALTER SYSTEM SET credcheck.password_min_length = ${password_min_length};
ALTER SYSTEM SET credcheck.password_min_special = 1;
ALTER SYSTEM SET credcheck.password_min_digit = 1;
ALTER SYSTEM SET credcheck.password_min_upper = 1;
ALTER SYSTEM SET credcheck.password_min_lower = 1;
SELECT pg_reload_conf();

DO \$\$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'admin') THEN
    CREATE ROLE admin LOGIN PASSWORD '$ADMIN_PW' CREATEROLE;
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'app_rw') THEN
    CREATE ROLE app_rw LOGIN PASSWORD '$RW_PW' CONNECTION LIMIT 50;
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'app_ro') THEN
    CREATE ROLE app_ro LOGIN PASSWORD '$RO_PW' CONNECTION LIMIT 15;
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'replicator') THEN
    CREATE ROLE replicator WITH REPLICATION LOGIN PASSWORD '$REPL_PW' CONNECTION LIMIT 5;
  END IF;
END \$\$;

REVOKE ALL ON DATABASE campus FROM PUBLIC;
GRANT CONNECT ON DATABASE campus TO admin, app_rw, app_ro;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
GRANT USAGE, CREATE ON SCHEMA public TO admin;
GRANT USAGE ON SCHEMA public TO app_rw, app_ro;

CREATE TABLE IF NOT EXISTS public.items (
  id SERIAL PRIMARY KEY,
  title VARCHAR(200) NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMP NOT NULL DEFAULT (NOW() AT TIME ZONE 'UTC'),
  attachment_key VARCHAR(300),
  attachment_name VARCHAR(200),
  attachment_type VARCHAR(100)
);
ALTER TABLE public.items OWNER TO admin;
ALTER SEQUENCE public.items_id_seq OWNER TO admin;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.items TO app_rw;
GRANT USAGE, SELECT ON SEQUENCE public.items_id_seq TO app_rw;
GRANT SELECT ON TABLE public.items TO app_ro;
GRANT pg_monitor TO app_ro;

SELECT pg_create_physical_replication_slot('replica_slot_1', true)
WHERE NOT EXISTS (SELECT 1 FROM pg_replication_slots WHERE slot_name = 'replica_slot_1');
EOF

chown postgres:postgres /tmp/init_db.sql
su - postgres -c "psql -v ON_ERROR_STOP=1 -f /tmp/init_db.sql"
shred -u /tmp/init_db.sql
umask 0022

# 6. Logical backup to S3 every 15 minutes (meets RPO = 15 min)
cat > /usr/local/bin/campus-pg-backup.sh <<EOF
#!/bin/bash
set -euo pipefail
TS=\$(date -u +%Y%m%dT%H%M%SZ)
OUT="/tmp/campus-\$${TS}.dump"
pg_dump -Fc -d campus -f "\$OUT"
aws s3 cp "\$OUT" "s3://${s3_bucket_name}/backups/pg/campus-\$${TS}.dump" --region "${aws_region}"
rm -f "\$OUT"
EOF
chmod 0755 /usr/local/bin/campus-pg-backup.sh

cat > /etc/systemd/system/campus-pg-backup.service <<'EOF'
[Unit]
Description=PostgreSQL logical backup to S3
After=postgresql.service

[Service]
Type=oneshot
User=postgres
ExecStart=/usr/local/bin/campus-pg-backup.sh
EOF

cat > /etc/systemd/system/campus-pg-backup.timer <<EOF
[Unit]
Description=Run PostgreSQL backup every ${rpo_minutes} minutes

[Timer]
OnBootSec=2min
OnUnitActiveSec=${rpo_minutes}min
Unit=campus-pg-backup.service

[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable --now campus-pg-backup.timer

# 7. Non-root Prometheus node_exporter (9100) & postgres_exporter (9187)
useradd --system --no-create-home --shell /usr/sbin/nologin prometheus || true

cd /tmp
curl -sfL https://github.com/prometheus/node_exporter/releases/download/v1.8.2/node_exporter-1.8.2.linux-amd64.tar.gz | tar xz
cp node_exporter-1.8.2.linux-amd64/node_exporter /usr/local/bin/
rm -rf node_exporter-1.8.2.linux-amd64

cat > /etc/systemd/system/node_exporter.service <<'EOF'
[Unit]
Description=Prometheus Node Exporter
After=network.target

[Service]
User=prometheus
ExecStart=/usr/local/bin/node_exporter
Restart=always

[Install]
WantedBy=multi-user.target
EOF

curl -sfL https://github.com/prometheus-community/postgres_exporter/releases/download/v0.16.0/postgres_exporter-0.16.0.linux-amd64.tar.gz | tar xz
cp postgres_exporter-0.16.0.linux-amd64/postgres_exporter /usr/local/bin/
rm -rf postgres_exporter-0.16.0.linux-amd64

cat > /etc/default/postgres_exporter <<EOF
DATA_SOURCE_NAME=postgresql://app_ro:$RO_PW@127.0.0.1:5432/campus?sslmode=disable
EOF
chown prometheus:prometheus /etc/default/postgres_exporter
chmod 0400 /etc/default/postgres_exporter

cat > /etc/systemd/system/postgres_exporter.service <<'EOF'
[Unit]
Description=Prometheus Postgres Exporter
After=postgresql.service

[Service]
User=prometheus
EnvironmentFile=/etc/default/postgres_exporter
ExecStart=/usr/local/bin/postgres_exporter
Restart=always

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now node_exporter postgres_exporter

# 8. CloudWatch Agent for DB logs + /mnt/pgdata disk usage
curl -sfL https://s3.amazonaws.com/amazoncloudwatch-agent/ubuntu/amd64/latest/amazon-cloudwatch-agent.deb -o /tmp/cw.deb
dpkg -i /tmp/cw.deb && rm -f /tmp/cw.deb

cat > /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json <<EOF
{
  "agent": { "metrics_collection_interval": 60 },
  "logs": {
    "logs_collected": {
      "files": {
        "collect_list": [
          {
            "file_path": "/var/log/postgresql/postgresql.log",
            "log_group_name": "/${resource_prefix}/db/postgresql",
            "log_stream_name": "db-primary-{instance_id}"
          }
        ]
      }
    }
  },
  "metrics": {
    "namespace": "CI6720/Database",
    "metrics_collected": {
      "disk": {
        "measurement": ["used_percent"],
        "resources": ["/mnt/pgdata"],
        "metrics_collection_interval": 60
      }
    }
  }
}
EOF
/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl -a fetch-config -m ec2 -c file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json -s

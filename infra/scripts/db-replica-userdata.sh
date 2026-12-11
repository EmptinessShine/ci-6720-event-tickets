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
chown -R postgres:postgres /mnt/pgdata

# 3. Build & install credcheck extension
cd /tmp
git clone --depth 1 https://github.com/HexaCluster/credcheck.git
make -C /tmp/credcheck
make -C /tmp/credcheck install
rm -rf /tmp/credcheck

systemctl stop postgresql
sleep 2

# 4. Wait for primary PostgreSQL and run pg_basebackup
REPL_PW=$(aws ssm get-parameter --region "${aws_region}" --name "/${resource_prefix}/db/repl_password" --with-decryption --query "Parameter.Value" --output text)
RO_PW=$(aws ssm get-parameter --region "${aws_region}" --name "/${resource_prefix}/db/app_ro_password" --with-decryption --query "Parameter.Value" --output text)

for _ in $(seq 1 60); do
  if PGPASSWORD="$REPL_PW" psql -h "${primary_ip}" -U replicator -d postgres -c "SELECT 1;" >/dev/null 2>&1; then
    break
  fi
  sleep 5
done

rm -rf /mnt/pgdata/16/main
mkdir -p /mnt/pgdata/16/main
chown -R postgres:postgres /mnt/pgdata

PG_PASSFILE="/tmp/.pgpass_repl"
echo "${primary_ip}:5432:*:replicator:$REPL_PW" > "$PG_PASSFILE"
chown postgres:postgres "$PG_PASSFILE"
chmod 0400 "$PG_PASSFILE"

su - postgres -c "PGPASSFILE=$PG_PASSFILE pg_basebackup -h ${primary_ip} -D /mnt/pgdata/16/main -U replicator -Fp -Xs -P -R -S replica_slot_1"
chmod 0700 /mnt/pgdata/16/main
shred -u "$PG_PASSFILE"

PG_CONF="/etc/postgresql/16/main/postgresql.conf"
PG_HBA="/etc/postgresql/16/main/pg_hba.conf"
sed -i "s|^data_directory = .*|data_directory = '/mnt/pgdata/16/main'|" "$PG_CONF"
sed -i "s|^#listen_addresses = .*|listen_addresses = '*'|" "$PG_CONF"
sed -i "s|^#password_encryption = .*|password_encryption = scram-sha-256|" "$PG_CONF"
cat >> "$PG_CONF" <<EOF
shared_preload_libraries = 'credcheck'
hot_standby = on
logging_collector = on
log_directory = '/var/log/postgresql'
log_filename = 'postgresql.log'
EOF
echo "host    all             all             10.44.0.0/16            scram-sha-256" >> "$PG_HBA"

systemctl start postgresql

# 5. Non-root Prometheus node_exporter (9100) & postgres_exporter (9187)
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

# 6. CloudWatch Agent for replica logs + /mnt/pgdata disk usage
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
            "log_stream_name": "db-replica-{instance_id}"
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

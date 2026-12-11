#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

apt-get update -y
apt-get install -y --no-install-recommends unzip ca-certificates curl jq netcat-openbsd unattended-upgrades

if ! command -v aws >/dev/null 2>&1; then
  curl -sfL https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip -o /tmp/awscliv2.zip
  unzip -q /tmp/awscliv2.zip -d /tmp && /tmp/aws/install && rm -rf /tmp/aws /tmp/awscliv2.zip
fi
dpkg-reconfigure -f noninteractive unattended-upgrades || true

# Detect AZ via IMDSv2
IMDS_TOKEN=$(curl -s -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 21600")
AZ=$(curl -s -H "X-aws-ec2-metadata-token: $IMDS_TOKEN" http://169.254.169.254/latest/meta-data/placement/availability-zone)

# Wait for k3s server API
for _ in $(seq 1 60); do
  if nc -z "${server_ip}" 6443; then
    break
  fi
  sleep 5
done

# Fetch k3s join token from SSM at boot
K3S_TOKEN=$(aws ssm get-parameter --region "${aws_region}" --name "/${resource_prefix}/k3s/token" --with-decryption --query "Parameter.Value" --output text)

curl -sfL https://get.k3s.io | K3S_URL="https://${server_ip}:6443" \
  K3S_TOKEN="$K3S_TOKEN" \
  INSTALL_K3S_EXEC="agent --node-label topology.kubernetes.io/zone=$AZ" sh -

# Non-root node_exporter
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

systemctl daemon-reload
systemctl enable --now node_exporter

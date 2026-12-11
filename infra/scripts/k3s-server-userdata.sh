#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

apt-get update -y
apt-get install -y --no-install-recommends unzip ca-certificates curl jq docker.io unattended-upgrades

if ! command -v aws >/dev/null 2>&1; then
  curl -sfL https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip -o /tmp/awscliv2.zip
  unzip -q /tmp/awscliv2.zip -d /tmp && /tmp/aws/install && rm -rf /tmp/aws /tmp/awscliv2.zip
fi
dpkg-reconfigure -f noninteractive unattended-upgrades || true
systemctl enable --now docker

# Fetch k3s join token from SSM at boot (never hard-coded)
K3S_TOKEN=$(aws ssm get-parameter --region "${aws_region}" --name "/${resource_prefix}/k3s/token" --with-decryption --query "Parameter.Value" --output text)

# Configure Traefik fixed NodePort 30080 for ALB Target Group
mkdir -p /var/lib/rancher/k3s/server/manifests
cat > /var/lib/rancher/k3s/server/manifests/traefik-config.yaml <<'EOF'
apiVersion: helm.cattle.io/v1
kind: HelmChartConfig
metadata:
  name: traefik
  namespace: kube-system
spec:
  valuesContent: |-
    deployment:
      kind: DaemonSet
    ports:
      web:
        nodePort: 30080
    service:
      type: NodePort
    logs:
      access:
        enabled: true
        format: json
EOF

curl -sfL https://get.k3s.io | INSTALL_K3S_EXEC="server \
  --tls-san ${server_ip} \
  --node-label topology.kubernetes.io/zone=ap-southeast-2a \
  --node-taint node-role.kubernetes.io/control-plane=true:NoSchedule" \
  K3S_TOKEN="$K3S_TOKEN" sh -

# ECR pull secret refresh script (uses EC2 Instance Profile, zero static keys)
cat > /usr/local/bin/refresh-ecr-secret.sh <<EOF
#!/bin/bash
set -euo pipefail
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
REGISTRY="${ecr_registry}"
PW=\$(aws ecr get-login-password --region "${aws_region}")
kubectl create namespace "${resource_prefix}" --dry-run=client -o yaml | kubectl apply -f -
kubectl -n "${resource_prefix}" create secret docker-registry regcred \
  --docker-server="\$REGISTRY" \
  --docker-username=AWS \
  --docker-password="\$PW" \
  --dry-run=client -o yaml | kubectl apply -f -
EOF
chmod 0755 /usr/local/bin/refresh-ecr-secret.sh
/usr/local/bin/refresh-ecr-secret.sh || true

cat > /etc/systemd/system/ecr-creds-refresh.service <<'EOF'
[Unit]
Description=Refresh ECR imagePullSecret in k3s
After=k3s.service

[Service]
Type=oneshot
ExecStart=/usr/local/bin/refresh-ecr-secret.sh
EOF

cat > /etc/systemd/system/ecr-creds-refresh.timer <<'EOF'
[Unit]
Description=Refresh ECR imagePullSecret every 8 hours

[Timer]
OnBootSec=1min
OnUnitActiveSec=8h
Unit=ecr-creds-refresh.service

[Install]
WantedBy=timers.target
EOF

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
systemctl enable --now ecr-creds-refresh.timer node_exporter

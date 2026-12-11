#!/bin/bash
set -euo pipefail
# Failover drill: promote standby replica (10.44.22.10) and repoint k8s Endpoints/campus-db
REPLICA_ID="${1:?Usage: $0 <replica-instance-id>}"
REPLICA_IP="${2:-10.44.22.10}"
REGION="${AWS_DEFAULT_REGION:-ap-southeast-2}"
NS="ci-rassul-kadyrov-6720"

echo "1. Promoting PostgreSQL replica ($REPLICA_ID) to primary via SSM..."
CMD_ID=$(aws ssm send-command \
  --region "$REGION" \
  --instance-ids "$REPLICA_ID" \
  --document-name "AWS-RunShellScript" \
  --parameters 'commands=["su - postgres -c \"/usr/lib/postgresql/16/bin/pg_ctl -D /mnt/pgdata/16/main promote\""]' \
  --query "Command.CommandId" --output text)

aws ssm wait command-executed --region "$REGION" --command-id "$CMD_ID" --instance-id "$REPLICA_ID"

echo "2. Repointing k8s Endpoints/campus-db to $REPLICA_IP:5432..."
kubectl -n "$NS" patch endpoints campus-db --type='json' \
  -p="[{\"op\":\"replace\",\"path\":\"/subsets/0/addresses/0/ip\",\"value\":\"$REPLICA_IP\"}]"

echo "3. Failover complete. Current Endpoints:"
kubectl -n "$NS" get endpoints campus-db -o wide

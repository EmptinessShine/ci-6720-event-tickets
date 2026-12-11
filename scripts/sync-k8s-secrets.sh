#!/bin/bash
set -euo pipefail
REGION="${AWS_DEFAULT_REGION:-ap-southeast-2}"
PREFIX="ci-rassul-kadyrov-6720"
NS="ci-rassul-kadyrov-6720"

SECRET_KEY=$(aws ssm get-parameter --region "$REGION" --name "/${PREFIX}/app/secret_key" --with-decryption --query "Parameter.Value" --output text)
DB_PW=$(aws ssm get-parameter --region "$REGION" --name "/${PREFIX}/db/app_rw_password" --with-decryption --query "Parameter.Value" --output text)

kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -
kubectl -n "$NS" create secret generic campus-app-secrets \
  --from-literal=secret_key="$SECRET_KEY" \
  --from-literal=db_password="$DB_PW" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "Synced campus-app-secrets from SSM Parameter Store to namespace $NS"

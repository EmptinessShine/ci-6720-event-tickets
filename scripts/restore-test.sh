#!/bin/bash
set -euo pipefail
# Restore test: download latest pg_dump from S3 into fresh DB campus_restore_test and measure duration
BUCKET="${1:-ci-rassul-kadyrov-6720-files-774666651474}"
REGION="${AWS_DEFAULT_REGION:-ap-southeast-2}"

START_TS=$(date +%s)
LATEST=$(aws s3 ls "s3://${BUCKET}/backups/pg/" --region "$REGION" | sort | tail -n1 | awk '{print $4}')
[ -n "$LATEST" ] || { echo "No backups found in s3://${BUCKET}/backups/pg/"; exit 1; }

echo "Downloading latest backup: $LATEST"
aws s3 cp "s3://${BUCKET}/backups/pg/${LATEST}" "/tmp/${LATEST}" --region "$REGION"

su - postgres -c "psql -c 'DROP DATABASE IF EXISTS campus_restore_test;'"
su - postgres -c "psql -c 'CREATE DATABASE campus_restore_test OWNER admin;'"
su - postgres -c "pg_restore --no-owner --role=admin -d campus_restore_test '/tmp/${LATEST}'"
su - postgres -c "psql -d campus_restore_test -c 'SELECT count(*) AS restored_items FROM public.items; SELECT id, title, created_at FROM public.items ORDER BY id DESC LIMIT 5;'"
rm -f "/tmp/${LATEST}"

END_TS=$(date +%s)
echo "Restore completed in $((END_TS - START_TS)) seconds (RTO target: 14400 seconds / 4 hours)"

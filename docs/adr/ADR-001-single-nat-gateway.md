# ADR-001: Single NAT Gateway for Private App and DB Subnets

## Context
The platform requires private `app` and `db` subnets across two availability zones (`ap-southeast-2a` and `ap-southeast-2b`) so that Kubernetes nodes and self-hosted PostgreSQL VMs have no public IP addresses while still reaching AWS APIs (ECR, S3, SSM, CloudWatch) and OS security patch mirrors. However, the personal variant enforces a strict **$25/month budget cap**, and each AWS NAT Gateway costs ~$0.045/hour (~$32.85/month) plus data processing.

## Decision
Deploy **one NAT Gateway** (`ci-rassul-kadyrov-6720-nat`) in `public-a` (`10.44.1.0/24`) shared by both private route tables (`app-a`, `app-b`, `db-a`, `db-b`).

## Alternatives Considered
1. **Two NAT Gateways (one per AZ)**: Eliminates cross-AZ egress dependency during an AZ-a failure, but costs ~$65.70/month idle — exceeding the $25/month budget cap by >2.6×.
2. **No NAT Gateway (public subnets or VPC Endpoints only)**: Avoids NAT hourly cost, but places VMs in public subnets or requires multiple paid Interface VPC Endpoints (~$7.30/month each for ECR, SSM, Logs).

## Consequences
- **Positive**: Halves NAT Gateway hourly cost during active labs and demo windows while keeping all 5 EC2 instances completely private (`PublicIP = None`).
- **Negative / Trade-off**: If `ap-southeast-2a` experiences a full AZ outage, private instances in `ap-southeast-2b` lose outbound internet egress until NAT is recreated in `public-b`. Existing in-flight client traffic via the multi-AZ ALB and `ap-southeast-2b` k3s nodes continues serving.

# ADR-004: SSM Parameter Store, Self-Hosted EC2 Runner, and ACM Self-Signed TLS

## Context
The platform must store secrets outside git/images, deploy from GitHub Actions without static AWS IAM access keys, and serve HTTPS on the ALB. In addition, the AWS Free Plan account (`774666651474`) enforces an Organization SCP (`p-igbm7jy4`) blocking `sts:AssumeRoleWithWebIdentity` (GitHub OIDC).

## Decision
1. **Secrets**: Store generated `random_password` values (`db_admin`, `db_app_rw`, `db_app_ro`, `db_repl`, `app_secret_key`, `k3s_token`) in **AWS SSM Parameter Store (`SecureString`)** instead of AWS Secrets Manager ($0.40/secret/month). Instances fetch secrets at boot using their IAM Instance Profile and write them to `0400` files.
2. **CI/CD Auth**: Run `deploy.yml` and `rollback.yml` on a **self-hosted GitHub Actions runner** on `k3s-server` using its EC2 IAM Instance Profile (`ci-rassul-kadyrov-6720-k3s-server-profile`) — zero static AWS keys in GitHub Secrets.
3. **TLS**: Import a Terraform-generated RSA-2048 self-signed certificate into **AWS ACM** for the ALB `:443` listener (`ELBSecurityPolicy-TLS13-1-2-2021-06`) and redirect `:80 → :443`.

## Alternatives Considered
1. **AWS Secrets Manager + GitHub OIDC**: Secrets Manager adds ~$2.40/month for 6 secrets, and GitHub OIDC is blocked by the account SCP.
2. **Static IAM User Access Keys in GitHub Secrets**: Violates zero-static-key security best practices.
3. **ACM Public Certificate**: Requires owning a public DNS domain and Route53 hosted zone.

## Consequences
- **Positive**: `$0.00` secret storage cost, zero static AWS credentials anywhere, and encrypted TLS 1.2/1.3 in transit on the ALB.
- **Negative / Trade-off**: Self-signed ACM certificates trigger a browser trust warning (`NET::ERR_CERT_AUTHORITY_INVALID`) and require `curl -k` in automated smoke tests; in production with a registered domain, swapping to a DNS-validated ACM public certificate eliminates the warning with zero application changes.

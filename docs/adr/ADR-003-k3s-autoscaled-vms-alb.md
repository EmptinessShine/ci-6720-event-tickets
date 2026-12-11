# ADR-003: k3s on Autoscaled EC2 VMs Behind Multi-AZ HTTPS ALB

## Context
The personal variant mandates `cluster = k3s-on-autoscaled-vms`, `traffic_pattern = scheduled-peaks`, `hpa_cpu_target = 50`, and `monthly_budget_usd = 25`.

## Decision
Deploy a lightweight **k3s** cluster in private `app` subnets:
- **1 control-plane node** (`k3s-server`, `t3.small` in `ap-southeast-2a`, tainted `control-plane=true:NoSchedule`) running Traefik DaemonSet config, ECR credential refresh timer, and the CI/CD self-hosted runner.
- **Auto Scaling Group** (`k3s-agents`, `t3.small`, `min=2`, `desired=2`, `max=4` spread across `ap-southeast-2a` and `ap-southeast-2b`) with **Target Tracking** (`ASGAverageCPUUtilization = 65%`) and **Scheduled Scaling Actions** (`0 13 * * *` scale-out to 3 for peak ticket drops; `0 17 * * *` scale-in to 2 off-peak).
- **Application Load Balancer** in `public-a` and `public-b` terminating HTTPS (`:443`) and forwarding to Traefik `NodePort 30080` with `/readyz` health checks.

## Alternatives Considered
1. **Amazon EKS**: Costs `$0.10/hour` (~$73/month) for the control plane alone, immediately breaking the `$25/month` budget cap.
2. **Fixed 3-node k3s without ASG**: Does not satisfy `k3s-on-autoscaled-vms` or `scheduled-peaks` node-level autoscaling.

## Consequences
- **Positive**: Zero managed control-plane fee, true two-level autoscaling (HPA at `50%` CPU for pods + ASG target-tracking & scheduled actions for nodes), and multi-AZ resilience.
- **Negative / Trade-off**: Single `k3s-server` node is a control-plane SPOF (existing pods keep serving through ALB + agents during a control-plane reboot, though scheduling pauses until it recovers).

# Architecture

## Overview

![BoxdMetrics architecture](architecture.png)

<sub>Editable source: [`architecture.svg`](architecture.svg).</sub>

## Request flow

1. The browser loads the React app, a static site hosted on Vercel.
2. The user picks `watched.csv`, `ratings.csv` and `diary.csv`. The app sends them in one multipart `POST` to the Lambda Function URL, with the `X-API-Key` header. CORS on the Function URL only allows the Vercel origin and two localhost ports (`infra/terraform/main.tf`).
3. Lambda runs the container image. Mangum (`main.handler`) turns the Function URL event into an ASGI request for FastAPI.
4. `POST /api/upload` checks the API key, the [rate limit](SECURITY.md#rate-limiting) and the 2 MB limit for each file (`src/backend/api/routes.py`).
5. pandas reads the three CSVs in memory and computes the stats (`src/backend/services/etl_letterboxd.py`): total films, favourite decade and how many films it holds, average rating, the weekday with most diary entries, and the oldest and newest release years.
6. The API returns the stats as JSON and discards the files. Nothing is stored.

## CI/CD

Three GitHub Actions workflows, all with third-party actions pinned by commit SHA:

| Workflow | Runs on | Steps | AWS access |
|----------|---------|-------|------------|
| `backend.yml` | PRs and pushes to `main` that touch `src/backend/` | Ruff, Bandit, pip-audit, Gitleaks, then pytest, a Docker build and a Trivy image scan. On push to `main` only: push to ECR and update the Lambda | Push to `main` only, through the OIDC deploy role |
| `terraform.yml` | PRs and pushes to `main` that touch `infra/terraform/` | fmt, validate, tflint, Trivy config scan, Ruff and Bandit on the kill-switch Lambda. On PRs: `terraform plan`, posted as a PR comment with the account ID masked. On push to `main`: `terraform apply`, after a manual approval | Read-only OIDC role on PRs; apply role on `main`, only inside the `production` Environment |
| `frontend.yml` | PRs and pushes to `main` that touch `src/frontend/` | `npm ci`, ESLint, Vite build | None |

Each workflow starts with a `changes` job, and the other jobs run only if their files changed (an `if:` gate). A workflow-level `paths:` filter would leave required checks pending forever on PRs that don't touch those files. With the gate, the jobs are skipped, and a skipped job counts as passed.

None of these workflows deploys the frontend. Vercel builds and hosts it.

## Infrastructure

The current version (V2) is serverless and defined in [`infra/terraform/`](../infra/terraform/): the Lambda function and its Function URL, ECR, IAM roles (including the two OIDC roles for GitHub Actions), CloudWatch logs and an alarm, SNS, an AWS Budget, and an S3 bucket that only holds the Terraform state. Region `eu-north-1`.

- It costs about $0.55/month (estimate, not from an AWS bill). Lambda fits in the free tier, and most of the estimate is CloudWatch Logs.
- The whole app can be destroyed and recreated from code in about 1 min 21 s of machine time (tested 2026-12-13). See [Rebuild from scratch](../infra/terraform/README.md#rebuild-from-scratch).

The first version (V1) ran on ECS Fargate in a VPC and cost $20 or more per month, because a container was always running. It is kept for reference in [`infra/terraform-legacy/`](../infra/terraform-legacy/), whose README explains the move to Lambda.

## Production monitoring

There is one CloudWatch alarm. If the API Lambda gets more than 300 invocations in 5 minutes, the alarm publishes to SNS, and the kill-switch Lambda sets the API's reserved concurrency to 0, so every request gets a 429 until someone reopens it ([runbook](../infra/terraform/README.md#kill-switch)). It reacts in about 5 to 10 minutes (CloudWatch metric delay plus the 5-minute period), not instantly.

| Metric | Source | Alert threshold |
|--------|--------|-----------------|
| Invocations | Lambda | > 300 per 5 min (kill switch) |
| Duration | Lambda | Planned: > 5 s (p99 latency, cold starts) |
| Errors | Lambda | Planned: > 1% error rate |

The monthly budget and the daily cost anomaly check send email only. Locally, Prometheus and Grafana cover request rate, latency and errors ([infra/monitoring](../infra/monitoring/README.md)).

## Performance

| Metric | Value | Notes |
|--------|-------|-------|
| Cold start | ~10 s (observed) | First request after the function has been idle, as seen in the browser. Not formally measured yet |
| Warm response | <200 ms (estimate) | Not measured yet |
| Max file size | 2 MB per file | `api/routes.py` |
| Rate limit | 3 req/min per IP | Can be worked around with many IPs (see [rate limiting](SECURITY.md#rate-limiting)) |
| Lambda memory | 512 MB | `infra/terraform/main.tf` |

## Engineering decisions

| Decision | Why | Trade-off |
|----------|-----|-----------|
| Lambda instead of ECS Fargate | The API sits idle for hours, so paying per request costs about $0.55/month instead of $20+ (estimates) | A cold start of about 10 s after idle time |
| Function URL instead of API Gateway | No extra cost, and CORS is set in one place | No API Gateway features such as usage plans or WAF |
| Container image instead of a ZIP | Portability, and dependencies such as pandas are easier to manage | A bigger artifact to build, scan and store in ECR |
| OIDC instead of access keys | No long-lived AWS credentials in GitHub. The deploy role only trusts `main` | The trust policy has to be kept in step with the branch rules |
| A separate read-only role for PR plans | Widening the deploy role to PRs would give every PR deploy rights | `ReadOnlyAccess` is broader than needed and can read the state ([known gaps](SECURITY.md#known-gaps)) |
| Apply on merge behind a GitHub Environment approval | Infra changes go through the same PR → merge path as code, and nothing changes in AWS until a person approves | The apply role has no IAM write rights, so IAM changes and new resource types are applied by hand first. The plan is re-run at apply time and can differ from the PR comment |
| A kill switch with reserved concurrency 0 | AWS Budgets only send alerts and never stop spending | It needs a manual reopen, and a flood can delay it at the current quota |
| Audit the lock file, not `requirements.txt` | The image installs from `requirements-lock.txt`, so that is what ships | The lock file has to be regenerated whenever a dependency changes |
| Terraform ignores `image_uri` after creation | CI deploys a SHA tag, and Terraform would otherwise roll it back to `:latest` | Terraform no longer shows which image is live |
| Keep the API key in the bundle and treat it as public | A server-side proxy would put every user behind Vercel's IPs, so the per-IP rate limit would throttle everyone together | The key only filters casual traffic ([API key](SECURITY.md#api-key-not-a-secret)) |

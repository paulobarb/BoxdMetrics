# BoxdMetrics

> Upload your Letterboxd CSV export and get a few stats about your viewing: total films, favourite decade, average rating and the weekday you watch most. A personal portfolio project: a FastAPI backend on AWS Lambda, deployed by a GitHub Actions pipeline with security checks, with the infrastructure defined in Terraform.

[![CI/CD](https://img.shields.io/github/actions/workflow/status/paulobarb/BoxdMetrics/backend.yml?label=CI%2FCD&style=flat-square)](https://github.com/paulobarb/BoxdMetrics/actions)
[![Infrastructure](https://img.shields.io/badge/Terraform-AWS%20Lambda-orange?style=flat-square&logo=terraform)](infra/terraform/)
[![License](https://img.shields.io/github/license/paulobarb/BoxdMetrics?style=flat-square)](LICENSE)

Live demo: [boxd-metrics.vercel.app](https://boxd-metrics.vercel.app)

## Overview

Every push or pull request to `main` that touches the backend runs Ruff linting and four security checks in GitHub Actions (Gitleaks, Bandit, pip-audit and Trivy). On a push, if they all pass, the pipeline pushes the container image to ECR and points the Lambda function at it. Terraform defines the AWS side, and every pull request that changes it runs fmt, validate, tflint, a Trivy config scan, and Ruff and Bandit on the kill-switch Lambda (`terraform.yml`). If those pass, it runs `terraform plan` against the real infrastructure with a read-only role and posts the result as a comment on the pull request. Every pull request that changes the frontend runs `npm ci`, ESLint and a Vite build (`frontend.yml`).

- The backend runs on Lambda, which should cost about $0.55/month at current traffic (estimate). The ECS Fargate version it replaced cost $20 or more.
- GitHub Actions logs in to AWS through OIDC, so no AWS keys are stored in the repository or in GitHub secrets.
- The API only accepts CORS requests from the Vercel site, has a basic rate limit, and runs under IAM roles that only reach the resources it uses. The [known gaps](#known-gaps) section lists what is still weak.

## Architecture

![BoxdMetrics architecture](docs/architecture.png)

<sub>Editable source: [`docs/architecture.svg`](docs/architecture.svg).</sub>

## Tech stack

| Category | Technology | Security role |
|----------|-----------|---------------|
| Frontend | React, Vite | Static site on Vercel; the API key it sends is public (see [API key](#api-key-not-a-secret)) |
| Backend | FastAPI, Python | Input validation, type checking, rate limiting |
| Serverless | AWS Lambda (Mangum) | No long-running server to attack; the function runs under its own IAM role |
| Container | Docker multi-stage on the AWS Lambda Python base image | Build tools stay in the builder stage |
| Registry | Amazon ECR | Image scanning on push, AES-256 encryption at rest |
| CI/CD | GitHub Actions | OIDC authentication, no long-lived AWS keys |
| SAST | Bandit, Ruff | Python vulnerability and lint checks |
| Secrets | Gitleaks | Secret detection in CI |
| Dependencies | pip-audit | Known CVEs in Python dependencies |
| Images | Trivy | OS and library vulnerabilities in the built image |
| IaC | Terraform, tflint, Trivy | Version-controlled infrastructure. `terraform.yml` runs fmt, validate, tflint, a Trivy config scan, and Ruff and Bandit on the kill-switch Lambda on every PR that touches `infra/terraform/`, with no AWS credentials. A second job then runs `terraform plan` with a read-only OIDC role and posts it as a PR comment |
| Frontend CI | ESLint, Vite | `frontend.yml` runs `npm ci`, lint and build on every PR that touches `src/frontend/`, with no secrets |
| Auth | AWS IAM + OIDC | Federated identity for CI |
| Monitoring | CloudWatch Logs (prod), Prometheus + Grafana (local) | Invocations alarm triggers a kill switch; budget and anomaly email alerts |

## Infrastructure as code

The `infra/` directory holds two versions of the infrastructure.

### [Current: serverless Lambda (V2)](infra/terraform/)

```hcl
# resources: Lambda, ECR, IAM, CloudWatch
# cost: ~$0.55/month (estimate)
# cold start: ~10 s observed (not formally measured yet)
# rebuild from scratch: ~1 min 21 s of machine time, tested 2026-12-13
```

The whole app can be destroyed and recreated from the Terraform code. The steps and timings are in [Rebuild from scratch](infra/terraform/README.md#rebuild-from-scratch).

- The Function URL only accepts CORS requests from the Vercel origin and two localhost ports.
- Lambda memory is set to 512 MB.
- CloudWatch keeps logs for 7 days, to keep log storage cheap.

### [Legacy: ECS Fargate (V1)](infra/terraform-legacy/)

```hcl
# resources: ECS Cluster, Fargate Tasks, VPC
# cost: ~$20+/month (always-on)
# use case: sustained load, custom networking requirements
```

Kept for reference. Its README explains why the project moved to Lambda.

## Local development

Prerequisites: Docker, Docker Compose, Node.js 22+

```bash
# Clone repository
git clone https://github.com/paulobarb/BoxdMetrics.git
cd BoxdMetrics

# Start frontend + backend + monitoring stack
docker-compose up --build -d
```

| Service | URL | Purpose |
|---------|-----|---------|
| Frontend | http://localhost:5174 | React app |
| API | http://localhost:8000 | FastAPI backend |
| API docs | http://localhost:8000/docs | OpenAPI/Swagger UI |
| Prometheus | http://localhost:9090 | Metrics scraping |
| Grafana | http://localhost:3000 | Dashboards (anonymous access with the Admin role) |

## Monitoring

### Production (CloudWatch)

One alarm exists: the API Lambda's invocations (`Invocations`, sum over 5 minutes) above 300 trigger the kill switch, which sets the API's reserved concurrency to 0 so every request gets a 429 until someone reopens it (see [infra/terraform/README.md](infra/terraform/README.md#kill-switch)). It reacts within about 5 to 10 minutes (CloudWatch metric delay plus the 5-minute period), not instantly. The other thresholds are still planned:

| Metric | Source | Alert threshold |
|--------|--------|-----------------|
| Invocations | Lambda | > 300 per 5 min (kill switch) |
| Duration | Lambda | Planned: > 5 s (p99 latency, cold starts) |
| Errors | Lambda | Planned: > 1% error rate |

### Local (Prometheus + Grafana)

Docker Compose loads two dashboards:

- [AppHealth.json](infra/monitoring/grafana/AppHealth.json) shows RED metrics: request rate, p95 latency and error rate.
- [Infrastructure.json](infra/monitoring/grafana/Infrastructure.json) shows USE metrics: CPU, memory growth and container restarts, for spotting leaks and resource limits.

[infra/monitoring/README.md](infra/monitoring/) describes each panel.

## Security

```
┌─────────────────────────────────────────────────────────────────────────────┐
│  THREAT MODEL                                                               │
├─────────────────────────────────────────────────────────────────────────────┤
│                                                                             │
│  Threat: Unauthorized API access                                            │
│  Mitigation: X-API-Key header check. The key ships in the frontend bundle,  │
│  so it only filters casual traffic; see "API key" below                     │
│                                                                             │
│  Threat: Credential leakage (Git commit)                                    │
│  Mitigation: Gitleaks in CI + secrets in GitHub Secrets / gitignored tfvars │
│                                                                             │
│  Threat: Dependency supply chain attack                                     │
│  Mitigation: pip-audit CVE scanning + lock files                            │
│                                                                             │
│  Threat: Container escape                                                   │
│  Mitigation: Lambda isolation + least-privilege role; Trivy for image CVEs  │
│                                                                             │
│  Threat: DDoS / billing attack                                              │
│  Mitigation: CORS origin blocking + rate limiting (slowapi)                 │
│  Note: Redis-backed locally; in-memory per Lambda instance in production    │
│                                                                             │
│  Threat: Injection (CSV parsing)                                            │
│  Mitigation: Pandas strict column validation, size limits (2MB max)         │
│                                                                             │
│  Threat: IAM privilege escalation                                           │
│  Mitigation: Least-privilege roles. The deploy role trusts only `main`;     │
│  the PR plan role is read-only                                              │
└─────────────────────────────────────────────────────────────────────────────┘
```

### API key (not a secret)

The frontend sends the key in the `X-API-Key` header, and Vite writes `VITE_*` variables into the JavaScript bundle at build time. Anyone can read it in the browser's DevTools, so treat it as public.

The key blocks requests from anyone who hasn't copied it from the app. It doesn't authenticate users, and it doesn't stop someone calling the API directly with `curl`. CORS doesn't stop that either, because only browsers enforce CORS.

What limits abuse today:
- 3 requests per minute per client. In production the limiter identifies the client by the source IP AWS hands to Lambda (`requestContext.http.sourceIp`), which the client can't set. The counter also lives in each Lambda instance's memory, so it resets on cold starts and isn't shared between instances. Someone with many IPs still gets 3 requests per minute per IP; the kill switch (see infra/terraform/README.md) is the ceiling for that.
- 2 MB file size limit.
- No data is stored. Each uploaded CSV is processed in memory and discarded.

To make the key a real secret, the frontend would need to call a server-side proxy (for example a Vercel function) that adds the key, so it never reaches the browser.

### Known gaps

These are open, most of them found by a Semgrep scan:
- If `API_SECRET_KEY` is not set, `core/config.py` falls back to `dev_secret_123`. Terraform always sets the variable in production, but the 503 "API key not configured" check in `core/security.py` can never trigger.
- Both Dockerfiles run as root; neither has a `USER` line.
- The local Redis connection uses `redis://`, without TLS. It only runs inside Docker Compose.
- Any push to `main` that changes `src/backend/**` or the workflow deploys, with no approval step. Moving the deploy to a GitHub Environment with required reviewers is planned.
- The alarm notifies only on the transition into ALARM. If the kill-switch invocation is lost (dropped after the 6-hour async retry window, or failing), the alarm stays in ALARM and does not fire again. The email from that first transition is the warning. There is no dead-letter queue.
- The kill switch Lambda shares the account's 10 concurrent executions with the API (reserved concurrency is impossible at that quota), so a flood can delay it. SNS invokes Lambda asynchronously, so a throttled kill-switch invocation waits in Lambda's async queue and is retried for up to 6 hours. The fix is a concurrency quota increase, then reserved concurrency for both functions.
- ECR tags are mutable, the Terraform state bucket has no customer-managed KMS key, and the PR plan role uses the broad `ReadOnlyAccess` policy (see the [Terraform README](infra/terraform/README.md#known-gaps)).

## Tests

CI runs the whole test suite: the ETL unit tests (`test_etl.py`) and the API route tests (`test_routes.py`), which cover auth, rate limiting and upload validation.

```bash
# Unit tests (pytest)
cd src/backend
pytest tests/ -v

# Security scan (Bandit)
bandit -r . -x tests/

# Dependency audit
pip-audit -r requirements-lock.txt

# Local security check
docker run --rm -v $(pwd):/code aquasec/trivy fs /code
```

## Project structure

```
BoxdMetrics/
├── src/
│   ├── backend/
│   │   ├── api/routes.py          # FastAPI endpoints
│   │   ├── core/
│   │   │   ├── security.py         # Auth, rate limiting
│   │   │   └── config.py           # Environment config
│   │   ├── services/
│   │   │   └── etl_letterboxd.py   # CSV processing logic
│   │   ├── main.py                 # Lambda handler entry
│   │   ├── Dockerfile              # Local development
│   │   ├── Dockerfile.aws          # Production Lambda image
│   │   └── tests/
│   │       ├── test_routes.py      # API integration tests
│   │       └── test_etl.py         # ETL unit tests
│   └── frontend/
│       ├── src/App.jsx             # React components
│       └── Dockerfile
├── infra/
│   ├── terraform/                  # Current Lambda infrastructure
│   ├── terraform-legacy/           # Old ECS Fargate version (reference only)
│   └── monitoring/                 
│       ├── prometheus.yml          # Scrape configurations
│       └── grafana/                # Provisioning and JSON dashboards
├── .github/workflows/
│   ├── backend.yml                 # CI/CD pipeline
│   ├── terraform.yml               # Terraform checks, plan comment on PRs
│   └── frontend.yml                # Frontend lint and build
├── docker-compose.yaml             # Local orchestration
└── README.md
```

## Performance

| Metric | Value | Notes |
|--------|-------|-------|
| Cold start | ~10 s (observed) | First request after the function has been idle, as seen in the browser. Not formally measured yet; to be confirmed with CloudWatch `Init Duration` |
| Warm response | <200 ms (estimate) | Not measured yet |
| Max file size | 2 MB | CSV upload limit |
| Rate limit | 3 req/min per client | Set in `api/routes.py`; can be bypassed (see [known gaps](#known-gaps)) |
| Monthly cost | ~$0.55 (estimate) | Not taken from an AWS bill. Lambda usage fits in the free tier; most of the estimate is CloudWatch Logs |

## License

MIT. See [LICENSE](LICENSE).

## Contact

Built by [Paulo Barbosa](https://github.com/paulobarb)

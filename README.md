# BoxdMetrics

Upload your Letterboxd export and get a few stats about your viewing: films watched, average rating, favourite decade and the weekday you log the most. A portfolio project: a FastAPI backend on AWS Lambda, infrastructure in Terraform, and a GitHub Actions pipeline with security checks.

[![CI/CD](https://img.shields.io/github/actions/workflow/status/paulobarb/BoxdMetrics/backend.yml?label=CI%2FCD&style=flat-square)](https://github.com/paulobarb/BoxdMetrics/actions)
[![Infrastructure](https://img.shields.io/badge/Terraform-AWS%20Lambda-orange?style=flat-square&logo=terraform)](infra/terraform/)
[![License](https://img.shields.io/github/license/paulobarb/BoxdMetrics?style=flat-square)](LICENSE)

**Live:** [boxd-metrics.vercel.app](https://boxd-metrics.vercel.app)

![BoxdMetrics results page, made from sample data](docs/screenshot.png)

## Try it

1. On Letterboxd, go to **Settings → Data → Export your data**. You get a ZIP file.
2. Unzip it.
3. Open [boxd-metrics.vercel.app](https://boxd-metrics.vercel.app) and add `watched.csv`, `ratings.csv` and `diary.csv` from the folder. The other files aren't used.

The first request after a quiet period can take about 10 seconds while the server starts (a Lambda cold start). The API never stores your files: they are deleted when the request ends ([security](docs/SECURITY.md)).

## What this project shows

- **Serverless on AWS, all in Terraform.** Lambda behind a Function URL, ECR, IAM, CloudWatch, SNS and a budget, defined in [`infra/terraform/`](infra/terraform/). The app was destroyed and rebuilt from code in about 1 min 21 s of machine time ([rebuild steps](infra/terraform/README.md#rebuild-from-scratch)).
- **No AWS keys in CI.** GitHub Actions logs in through OIDC. The deploy role trusts only `main`, and a separate read-only role runs `terraform plan` on pull requests and posts it as a PR comment. After the merge, `terraform apply` waits for a manual approval in a GitHub Environment ([`oidc.tf`](infra/terraform/oidc.tf), [`terraform.yml`](.github/workflows/terraform.yml)).
- **Checks on what actually ships.** Gitleaks, Ruff, Bandit, pip-audit on the lock file the image installs from, and a Trivy scan of the built image, before every deploy ([`backend.yml`](.github/workflows/backend.yml)). Third-party actions are pinned by commit SHA.
- **A kill switch for runaway cost.** Budget alerts only send email, so on top of a $10 monthly budget there is a kill switch: more than 300 invocations in 5 minutes sets the API's concurrency to 0 ([`kill_switch.tf`](infra/terraform/kill_switch.tf)). Estimated cost is about $0.55/month, down from $20+ on the earlier ECS Fargate version.
- **Weak spots written down.** The API key ships in the browser bundle and is treated as public, and the other open issues are listed in [known gaps](docs/SECURITY.md#known-gaps).

## Architecture

![BoxdMetrics architecture](docs/architecture.png)

The React app on Vercel sends the three CSV files to a Lambda Function URL. FastAPI (through Mangum) checks the API key, the rate limit and the file sizes, pandas computes the stats in memory, and the API returns JSON. Nothing is stored.

More in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): request flow, the three CI/CD workflows, monitoring, and the engineering decisions with their trade-offs.

## Run it locally

You need Docker with Compose.

```bash
git clone https://github.com/paulobarb/BoxdMetrics.git
cd BoxdMetrics
docker compose up --build -d
```

Open http://localhost:5174. The stack also starts the API on :8000, Prometheus on :9090 and Grafana on :3000. Tests, lint commands and the project layout are in [docs/LOCAL_DEVELOPMENT.md](docs/LOCAL_DEVELOPMENT.md).

## Tech stack

| Layer | Tools |
|-------|-------|
| Frontend | React 19, Vite, hosted on Vercel |
| Backend | Python 3.12, FastAPI, pandas, slowapi, Mangum |
| Cloud | AWS Lambda (container image), ECR, IAM, CloudWatch, SNS, Budgets, S3 (Terraform state) |
| Infrastructure as code | Terraform, tflint |
| CI/CD | GitHub Actions with OIDC |
| Security checks | Gitleaks, Ruff, Bandit, pip-audit, Trivy |
| Local monitoring | Prometheus, Grafana |

## Documentation

| Document | For |
|----------|-----|
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | How it works and why it's built this way |
| [docs/SECURITY.md](docs/SECURITY.md) | Threat model, API key, rate limiting, known gaps |
| [docs/LOCAL_DEVELOPMENT.md](docs/LOCAL_DEVELOPMENT.md) | Running it locally, tests and checks |
| [infra/terraform/README.md](infra/terraform/README.md) | AWS resources, cost, kill switch runbook, rebuild steps |
| [infra/monitoring/README.md](infra/monitoring/README.md) | Local Prometheus and Grafana dashboards |
| [infra/terraform-legacy/README.md](infra/terraform-legacy/README.md) | The old ECS Fargate version and why it was replaced |

## License

MIT. See [LICENSE](LICENSE).

## Contact

Built by [Paulo Barbosa](https://github.com/paulobarb)

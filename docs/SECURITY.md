# Security

The app handles three CSV files from a Letterboxd export (`watched.csv`, `ratings.csv`, `diary.csv`). The API reads them, returns the stats and discards them. Starlette moves an upload above 1 MB to a temporary file on disk (`/tmp` on Lambda), which it deletes when the request ends. Nothing is written to a database or a bucket. Error messages go to CloudWatch Logs, which keeps them for 7 days (`infra/terraform/main.tf`).

## Threat model

| Threat | Mitigation | Where |
|--------|-----------|-------|
| Unauthorized API access | `X-API-Key` header check. The key ships in the frontend bundle, so it only filters casual traffic (see [API key](#api-key-not-a-secret)) | `src/backend/core/security.py` |
| Credential leak in a commit | Gitleaks in CI. Secrets live in GitHub Secrets or the gitignored `terraform.tfvars` | `.github/workflows/backend.yml` |
| Dependency supply chain | pip-audit on the lock file the image installs from, GitHub Actions pinned by SHA | `.github/workflows/backend.yml`, `src/backend/requirements-lock.txt` |
| Container escape | Lambda isolation, a least-privilege execution role, and Trivy for image CVEs | `infra/terraform/main.tf`, `.github/workflows/backend.yml` |
| DDoS or billing attack | CORS limited to the Vercel origin (plus two localhost ports), [rate limiting](#rate-limiting), a budget alert and a kill switch | `infra/terraform/main.tf`, `cost.tf`, `kill_switch.tf` |
| Malformed or oversized CSV | 2 MB limit per file, required columns checked (a missing column currently returns a generic 500, see [known gaps](#known-gaps)), values parsed with `errors="coerce"` | `src/backend/api/routes.py`, `src/backend/services/etl_letterboxd.py` |
| IAM privilege escalation | The deploy role trusts only `main` and can only push to one ECR repo and update one Lambda. The PR plan role is read-only. The apply role trusts only the `production` GitHub Environment, which needs a manual approval, and has no IAM write rights, so it can't escalate | `infra/terraform/oidc.tf` |

## API key (not a secret)

The frontend sends the key in the `X-API-Key` header, and Vite writes `VITE_*` variables into the JavaScript bundle at build time. Anyone can read it in the browser's DevTools, so treat it as public.

The key blocks requests from anyone who hasn't copied it from the app. It doesn't authenticate users, and it doesn't stop someone calling the API directly with `curl`. CORS doesn't stop that either, because only browsers enforce CORS.

What limits abuse today:
- The [rate limit](#rate-limiting) of 3 requests per minute per IP.
- The 2 MB file size limit.
- No data is stored. Each uploaded CSV is discarded when the request ends, including the temporary file Starlette writes for uploads above 1 MB.

To make the key a real secret, the frontend would need to call a server-side proxy (for example a Vercel function) that adds the key, so it never reaches the browser. That is deferred: behind a proxy every request would come from Vercel's IPs, so the per-IP rate limit would throttle all users together.

## Rate limiting

`POST /api/upload` allows 3 requests per minute per client (`@limiter.limit("3/minute")` in `src/backend/api/routes.py`). The client is identified by slowapi's `get_remote_address` (`src/backend/core/security.py`). On Lambda that is the source IP AWS hands to the function (`requestContext.http.sourceIp`), which the client can't set.

The counter lives in Redis locally and in each Lambda instance's memory in production. In production it resets on a cold start and isn't shared between instances. Someone with many IPs still gets 3 requests per minute per IP. The ceiling for that is the [kill switch](../infra/terraform/README.md#kill-switch).

## CI security checks

`.github/workflows/backend.yml`, on every PR and push to `main` that touches the backend:
- Ruff (lint) and Bandit (Python SAST).
- pip-audit on `requirements-lock.txt` and `requirements-dev.txt`.
- Gitleaks (secrets in the Git history).
- Trivy on the built Lambda image.

`.github/workflows/terraform.yml`, on every PR that touches `infra/terraform/`:
- tflint and a Trivy config scan of the Terraform code.
- Ruff and Bandit on the kill-switch Lambda.

All third-party actions are pinned by commit SHA. AWS access from CI is OIDC only, with no access keys stored anywhere.

## Known gaps

These are open, most of them found by a Semgrep scan:
- The API docs are public in production. `src/backend/main.py` hides `/docs` and `/redoc` only when `ENVIRONMENT == "production"`, but Terraform only allows `dev` or `prod` (`infra/terraform/variables.tf`), so the Lambda runs with `prod` and the docs stay on.
- A CSV with a missing column gets a generic 500 "Data processing failed." instead of a 400 that names the column. `validate_columns` in `services/etl_letterboxd.py` raises the 400, but `api/routes.py` calls the ETL inside `except Exception`, which turns it into a 500.
- If `API_SECRET_KEY` is not set, `core/config.py` falls back to `dev_secret_123`. Terraform always sets the variable in production, but the 503 "API key not configured" check in `core/security.py` can never trigger.
- The local Docker images run as root: neither `src/backend/Dockerfile` nor `Dockerfile.aws` has a `USER` line. On Lambda this doesn't apply, because AWS runs an image without `USER` as a least-privileged user.
- The local Redis connection uses `redis://`, without TLS. It only runs inside Docker Compose.
- Any push to `main` that changes `src/backend/**` or the workflow deploys, with no approval step. Moving the deploy to a GitHub Environment with required reviewers is planned.
- The alarm notifies only on the transition into ALARM. If the kill-switch invocation is lost (dropped after the 6-hour async retry window, or failing), the alarm stays in ALARM and does not fire again. The email from that first transition is the warning. There is no dead-letter queue.
- The kill switch Lambda shares the account's 10 concurrent executions with the API (reserved concurrency is impossible at that quota), so a flood can delay it. SNS invokes Lambda asynchronously, so a throttled kill-switch invocation waits in Lambda's async queue and is retried for up to 6 hours. The fix is a concurrency quota increase, then reserved concurrency for both functions.
- ECR tags are mutable, the Terraform state bucket has no customer-managed KMS key, and the PR plan role uses the broad `ReadOnlyAccess` policy (see the [Terraform README](../infra/terraform/README.md#known-gaps)).

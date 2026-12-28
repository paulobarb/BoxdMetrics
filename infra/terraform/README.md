# Terraform: serverless Lambda (V2)

> Status: production. Estimated cost: ~$0.55/month at ~100 requests/day (estimate; see [Monthly cost](#monthly-cost)).

The API gets hours or days between requests, so paying per millisecond of Lambda time costs far less than keeping a server running all day. The trade-off is a cold start on the first request after the function has been idle.

## Design decisions

| Decision | Reason |
|----------|--------|
| Lambda over ECS | ~97% cheaper (~$20 → ~$0.55/month) for this traffic |
| Function URL over API Gateway | No extra cost, simpler CORS |
| Container image over ZIP | Portability, easier dependency management |
| OIDC over access keys | No long-lived AWS credentials in CI/CD |
| Terraform over SAM/CDK | Every resource written out in plain HCL |

## Architecture

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                              AWS Cloud (eu-north-1)                         │
│                                                                             │
│   ┌─────────────────────────────────────────────────────────────────────┐   │
│   │                         IAM & Security                              │   │
│   │  ┌─────────────────────┐      ┌─────────────────────────────────┐   │   │
│   │  │  GitHub OIDC        │      │  GitHub Actions Role            │   │   │
│   │  │  (Federated Trust)  │─────▶│  • ECR push/pull                │   │   │
│   │  │  deploy: main only  │      │  • Lambda update-code           │   │   │
│   │  └─────────────────────┘      │  • No IAM permissions           │   │   │
│   │         │                     └─────────────────────────────────┘   │   │
│   │         │  No AWS credentials in GitHub                             │   │
│   │         ▼                                                           │   │
│   │ ┌─────────────────────────────────────────────────────────────────┐ │   │
│   │ │GitHub Actions can assume role via sts:AssumeRoleWithWebIdentity │ │   │
│   │ └─────────────────────────────────────────────────────────────────┘ │   │
│   │ ┌─────────────────────────────────────────────────────────────────┐ │   │
│   │ │Lambda execution role: CloudWatch Logs only                      │ │   │
│   │ └─────────────────────────────────────────────────────────────────┘ │   │
│   └─────────────────────────────────────────────────────────────────────┘   │
│                                                                             │
│   ┌─────────────────────────────────────────────────────────────────────┐   │
│   │                         Compute Layer                               │   │
│   │                                                                     │   │
│   │  ┌──────────────────┐          ┌────────────────────────────┐       │   │
│   │  │  ECR Registry    │          │     Lambda Function        │       │   │
│   │  │  ─────────────   │          │  ┌─────────────────────┐   │       │   │
│   │  │  boxdmetrics     │─────────▶│  │ Container Image     │   │       │   │
│   │  │  -api-prod       │   Push   │  │ ┌───────────────┐   │   │       │   │
│   │  │  ┌─────────┐     │          │  │ │ Python 3.12   │   │   │       │   │
│   │  │  │ :latest │◀────┼──────────│  │ │ FastAPI       │   │   │       │   │
│   │  │  │ :sha    │     │  Image   │  │ │ Mangum        │   │   │       │   │
│   │  │  └─────────┘     │          │  │ └───────────────┘   │   │       │   │
│   │  └──────────────────┘          │  └─────────────────────┘   │       │   │
│   │                                │            │               │       │   │
│   │                                │            ▼               │       │   │
│   │                                │      ┌─────────────┐       │       │   │
│   │                                │      │ 30s timeout │       │       │   │
│   │                                │      │  512MB RAM  │       │       │   │
│   │                                │      └─────────────┘       │       │   │
│   │                                └────────────────────────────┘       │   │
│   │                                                                     │   │
│   │                      ┌─────────────────────────────┐                │   │
│   │                      │         Function URL        │                │   │
│   │                      │  ─────────────────────────  │                │   │
│   │                      │  https://xxx.lambda-url...  │                │   │
│   │                      │  Authorization: NONE        │                │   │
│   │                      │  CORS: Vercel + localhost   │                │   │
│   │                      └─────────────────────────────┘                │   │
│   └─────────────────────────────────────────────────────────────────────┘   │
│                                                                             │
│   ┌─────────────────────────────────────────────────────────────────────┐   │
│   │                             Observability                           │   │
│   │                                                                     │   │
│   │              /aws/lambda/boxdmetrics-api-prod                       │   │
│   │                └── 7-day log retention                              │   │
│   │                                                                     │   │
│   └─────────────────────────────────────────────────────────────────────┘   │
└─────────────────────────────────────────────────────────────────────────────┘
```

## Resources

### Compute

| Resource | Purpose | Configuration |
|----------|---------|---------------|
| `aws_ecr_repository.api` | Container image storage | AES256 encryption, scan on push, mutable tags |
| `aws_ecr_lifecycle_policy.api` | Limits image storage | Keeps the 5 newest images, expires the rest |
| `aws_lambda_function.api` | Runs the API | 512 MB RAM, 30 s timeout, container image |
| `aws_lambda_function_url.api_url` | HTTPS endpoint | CORS restricted to listed origins |

### Logs

The API stores no data: each CSV is discarded when the request ends (see [Security](../../docs/SECURITY.md)).

| Resource | Purpose | Configuration |
|----------|---------|---------------|
| `aws_cloudwatch_log_group.api` | Execution logs | 7-day retention |

### Cost alerts (`cost.tf`)

| Resource | Purpose | Configuration |
|----------|---------|---------------|
| `aws_budgets_budget.monthly` | Monthly spend alert | $10/month; emails at 50%, 80% and 100% actual and 100% forecasted |
| `aws_ce_anomaly_subscription.daily` | Unusual spend alert | Daily email when an anomaly has an impact of $1 or more. Uses the existing `SERVICE` monitor, which Terraform does not manage |

### Kill switch (`kill_switch.tf`)

| Resource | Purpose | Configuration |
|----------|---------|---------------|
| `aws_cloudwatch_metric_alarm.api_invocations` | Detects an invocation spike | `Invocations` of the API, sum over 5 min, more than 300 |
| `aws_sns_topic.kill_switch` | Carries the alarm | Unencrypted on purpose (Trivy `AWS-0095` ignored): alarms can't publish to the AWS-managed key, and a customer-managed key costs ~$1/month |
| `aws_sns_topic_subscription.kill_switch_lambda` / `kill_switch_email` | Delivery | The kill-switch Lambda, and `var.alert_email` (confirm it once from the inbox) |
| `aws_lambda_function.kill_switch` | Throttles the API | Python 3.12, 128 MB, 10 s; sets the API's reserved concurrency to 0 |
| `aws_lambda_permission.kill_switch_sns` | Lets SNS invoke it | Source limited to the topic |
| `aws_iam_role.kill_switch` + `aws_iam_role_policy.kill_switch` | Its permissions | `lambda:PutFunctionConcurrency` on the API function only, log writes on its own log group |
| `aws_cloudwatch_log_group.kill_switch` | Its logs | 7-day retention |

### IAM

| Resource | Purpose | Configuration |
|----------|---------|---------------|
| `data.aws_iam_openid_connect_provider.github` | Lets GitHub Actions log in | Existing provider, looked up with a `data` source (not created here) |
| `aws_iam_role.github_actions` | CI/CD deployment | Trust limited to the main branch |
| `aws_iam_role_policy.github_actions_policy` | Deployment permissions | ECR and Lambda only |
| `aws_iam_role.github_readonly` | `terraform plan` on PRs (`GitHub_Actions_Plan_Role`) | Trust limited to `pull_request` events of this repo |
| `aws_iam_role_policy_attachment.github_readonly_policy` | Plan permissions | AWS-managed `ReadOnlyAccess` |
| `aws_iam_role.github_apply` | `terraform apply` after a merge to `main` (`GitHub_Actions_Apply_Role`) | Trust limited to jobs in the `terraform` GitHub Environment of this repo |
| `aws_iam_role_policy_attachment.github_apply_read` | Apply reads (refresh) | AWS-managed `ReadOnlyAccess` |
| `aws_iam_role_policy.github_apply_write` | Apply writes | Only the actions this config uses, on `boxdmetrics-*` names and the state file. No IAM writes, only `iam:PassRole` for the two Lambda roles |
| `aws_iam_role.lambda_execution_role` | Lambda runtime | CloudWatch Logs only (`AWSLambdaBasicExecutionRole`) |

### Terraform state

| Resource | Purpose | Configuration |
|----------|---------|---------------|
| `aws_s3_bucket.terraform_state` | State bucket | Versioned, encrypted, all public access blocked (`aws_s3_bucket_public_access_block.terraform_state`). It is the Terraform backend (`prod/terraform.tfstate`), with native S3 locking (`use_lockfile`) |
| `random_id.suffix` | Unique bucket names | 4 random bytes |

## Monthly cost

| Service | Estimate | Notes |
|---------|----------|-------|
| Lambda | $0.02 | Covered by the free tier |
| CloudWatch Logs | $0.50 | 7-day retention |
| S3 | $0.01 | Terraform state bucket only |
| ECR | $0.00 | One small image, free tier |
| Data transfer | $0.02 | Outbound through the Function URL |
| Total | ~$0.55 | Grows with usage |

The estimate assumes ~100 requests/day at ~200 ms each.

Cost limits in place: 7-day log retention, the monthly budget alerts, the daily anomaly alerts and the ECR lifecycle policy (5 images). The budget and anomaly alerts only send email: they warn, they do not stop spending. The [kill switch](#kill-switch) is what stops it. Reserved concurrency (not possible at the current quota) and S3 lifecycle rules are not set up.

Set these two values in `terraform.tfvars` (gitignored):

```hcl
alert_email              = "you@example.com"
cost_anomaly_monitor_arn = "arn:aws:ce::<account-id>:anomalymonitor/<monitor-id>"
```

Find the monitor ARN with `aws ce get-anomaly-monitors`. The account needs an existing `SERVICE` monitor.

## Kill switch

This is the cost ceiling for abuse from many IPs, which the per-IP rate limit can't stop. If the API gets more than 300 invocations in 5 minutes, the alarm publishes to SNS, and the kill-switch Lambda sets the API's reserved concurrency to 0. Every request then gets a 429. It reacts in about 5 to 10 minutes (CloudWatch metric delay plus the 5-minute period), not instantly. The threshold is `local.kill_switch_invocations_per_5min` in `kill_switch.tf`.

The kill switch shares the account's 10 concurrent executions with the API, so a flood can delay it. A concurrency quota increase, then reserved concurrency for both functions, would fix that.

**Check whether it fired:** you get an email, and this shows `"ReservedConcurrentExecutions": 0` (it prints `{}` when the API is open):

```bash
aws lambda get-function-concurrency --function-name boxdmetrics-api-prod
```

**Reopen the API** (after finding out what caused the spike):

```bash
aws lambda delete-function-concurrency --function-name boxdmetrics-api-prod
```

`terraform apply` also resets it, because the API function has no reserved concurrency in the configuration. Be careful: running it during an ongoing attack reopens the API.

## Deployment flow

```
GitHub push
│
├─ Security scan
│  ├── Gitleaks ──▶ secrets detection
│  ├── Ruff ──────▶ linting
│  ├── Bandit ────▶ Python SAST
│  └── pip-audit ─▶ dependency CVEs
│
├─ Build and scan
│  ├── pytest ────▶ all tests
│  ├── docker build
│  └── trivy ─────▶ image CVE scan
│      └── (fails on HIGH/CRITICAL)
│
└─ Deploy
   ├── docker push ───────────────────┐
   │   ├── ECR tag: <sha>             │
   │   └── ECR tag: latest            │
   │                                  ▼
   └── aws lambda update-function-code
       └── boxdmetrics-api-prod
```

- Every image is also tagged with its commit SHA, so an older version can be redeployed. The tags are mutable, though, so `latest` (and in principle a SHA tag) can be overwritten.
- CI points the Lambda at the SHA tag. Terraform sets `:latest` only when it creates the function and ignores `image_uri` after that (`lifecycle.ignore_changes`), so a `terraform apply` never rolls back a deploy.
- The deploy only runs if every security check passes.
- CI logs in through OIDC; no AWS credentials are stored in the repository.

## Rebuild from scratch

Tested on 2026-12-13: everything except the state bucket and the GitHub Actions role was destroyed and recreated from this code.

| Step | Machine time |
|------|--------------|
| 1. `terraform apply` of ECR only | ~1 s |
| 2. Build and push the first image (build cached, mostly upload) | 31.5 s |
| 3. `terraform apply` of everything else (17 resources) | 39.9 s |
| 4. Vercel redeploy with the new Function URL | 9 s |
| **Total** | **~1 min 21 s** |

These are the times the tools took to run. Reading plans, typing commands and confirming the email took longer.

Why it takes two applies: the Lambda uses `<ecr>:latest`, and a new ECR repository is empty (`force_delete` removes the images on destroy). A single apply fails when it creates the Lambda, and CI can't fill the gap because `update-function-code` needs the function to exist.

```bash
cd infra/terraform

# Destroy the app. A plain `terraform destroy` fails: the state bucket has prevent_destroy.
# Dependent resources (Function URL, alarm, subscriptions, the GitHub Actions policy...) go with these.
terraform destroy \
  -target=aws_ecr_repository.api -target=aws_lambda_function.api \
  -target=aws_iam_role.lambda_execution_role -target=aws_cloudwatch_log_group.api \
  -target=aws_lambda_function.kill_switch -target=aws_iam_role.kill_switch \
  -target=aws_cloudwatch_log_group.kill_switch -target=aws_sns_topic.kill_switch \
  -target=aws_budgets_budget.monthly -target=aws_ce_anomaly_subscription.daily

# 1. ECR first
terraform apply -target=aws_ecr_repository.api -target=aws_ecr_lifecycle_policy.api

# 2. First image (same build flags as CI; needs docker buildx)
REPO_URL=$(terraform output -raw ecr_repository_url)
aws ecr get-login-password --region eu-north-1 \
  | docker login --username AWS --password-stdin ${REPO_URL%%/*}
docker build --provenance=false --sbom=false --platform linux/amd64 \
  -f ../../src/backend/Dockerfile.aws -t ${REPO_URL}:latest ../../src/backend
docker push ${REPO_URL}:latest

# 3. Everything else
terraform plan -out=tfplan && terraform apply tfplan && rm tfplan
```

Manual steps that remain:

- Set `VITE_API_URL` in Vercel to `<live_api_url>api/upload` and redeploy. The Function URL changes on every rebuild.
- Confirm the SNS subscription email, or the kill-switch alerts never arrive.
- CloudWatch logs from before the rebuild are lost.
- The app is down from the destroy until the Vercel redeploy.

## Security

### Function URL and CORS

```hcl
# CORS: browsers may only call from these origins
resource "aws_lambda_function_url" "api_url" {
  authorization_type = "NONE"  # App-level auth, not AWS SigV4

  cors {
    allow_origins = [
      "http://localhost:5174",              # Local dev
      "http://localhost:3001",              # Alt local
      "https://boxd-metrics.vercel.app"     # Production
    ]
    allow_methods = ["POST"]
    allow_headers = ["*"]
    allow_credentials = true
    max_age = 86400
  }
}
```

CORS only controls what a browser lets a web page do. A page on another site can't read the API's responses, but a request sent with `curl` or a script, or any request that skips the preflight, still reaches Lambda and is billed. The rate limit and the API key below are the only other checks, and neither stops a determined caller (see [API key](../../docs/SECURITY.md#api-key-not-a-secret)).

### Application (FastAPI)

```python
# Header-based API key check (core/security.py)
async def verify_api_key(x_api_key: str | None = Header(None)):
    if not API_KEY:
        raise HTTPException(status_code=503, detail="API key not configured")
    if not x_api_key or not secrets.compare_digest(x_api_key.encode(), API_KEY.encode()):
        raise HTTPException(status_code=401, detail="Invalid API key")
    return True

# Rate limiting per client (core/security.py): keyed on the Lambda source IP
# (requestContext.http.sourceIp, via get_remote_address), 3/minute per IP
@limiter.limit("3/minute")
```

### IAM

| Role | Allowed actions | Resource |
|------|-----------------|----------|
| `lambda_execution_role` (via `lambda_basic_execution`) | `logs:CreateLogGroup`, `logs:CreateLogStream`, `logs:PutLogEvents` | CloudWatch only |
| `kill_switch` | `lambda:PutFunctionConcurrency`; `logs:CreateLogStream`, `logs:PutLogEvents` | The API function only; the kill-switch Lambda's own log group |

The GitHub Actions role can only be assumed by workflows running on `main`. It can push and pull images in this environment's ECR repository and update the code of this one Lambda function. It has no IAM permissions and can't create or delete resources.

### Other hardening

```hcl
# ECR encryption
encryption_configuration {
  encryption_type = "AES256"
}

# ECR scans every image on push
image_scanning_configuration {
  scan_on_push = true
}

# Secrets marked sensitive
variable "api_secret_key" {
  sensitive = true
}
```

### API key

`api_secret_key` is marked `sensitive = true`, so Terraform hides it in plan output, and it reaches the function as a Lambda environment variable. FastAPI checks it on every request. The app must never log it or return it in an error message.

The frontend sends this key from the browser, so it is visible in the JavaScript bundle and is not a real secret. See [API key](../../docs/SECURITY.md#api-key-not-a-secret).

### Known gaps

Semgrep and Trivy scans of this directory flagged these, and they are still open:
- ECR tags are mutable (`image_tag_mutability = "MUTABLE"`). The deploy pushes `:latest` every time, and an immutable repository would reject the second push. Trivy rule `AWS-0031` is ignored for this reason.
- The PR plan role uses the AWS-managed `ReadOnlyAccess` policy. It is broader than the plan needs, and it can read the state, which holds the API key. A custom policy would break the plan every time a new resource type is added.
- Pull requests from forks get no plan: GitHub gives them no OIDC token and no secrets, so the job is skipped.
- The Terraform state bucket uses SSE-S3, not a customer-managed KMS key (about $1/month per key). Trivy rule `AWS-0132` is ignored for this reason.
- The kill-switch SNS topic is unencrypted: CloudWatch alarms can't publish to a topic encrypted with the AWS-managed `alias/aws/sns` key, and a customer-managed key costs ~$1/month. Trivy rule `AWS-0095` is ignored for this reason.

The gaps in the application and the pipeline are listed in the [security doc](../../docs/SECURITY.md#known-gaps).

## CI checks

`.github/workflows/terraform.yml` runs on every pull request to `main`. A `changes` job decides whether `infra/terraform/**` or the workflow file itself was touched, and the checks and plan jobs run only if it was. On a push to `main` that touches those files, `terraform-checks` runs again, then `terraform-apply`. A skipped job counts as passed, so the check can be required without blocking other PRs.

### Checks job

`terraform-checks` runs, in `infra/terraform`:

1. Ruff 0.15.6 and Bandit on `kill_switch/`. That Lambda is deployed by Terraform, not by `backend.yml`, so it is linted here.
2. `terraform fmt -check -recursive`
3. `terraform init -backend=false -input=false -lockfile=readonly`: no S3 access, and it fails if `.terraform.lock.hcl` is out of date.
4. `terraform validate`
5. `tflint --init` and `tflint --format compact`
6. Trivy config scan, `HIGH` and `CRITICAL`, with `.trivyignore`

This job has no AWS credentials and no `id-token: write`.

### Plan job

`terraform-plan` runs only on pull requests, after `terraform-checks` passes, and not on PRs from forks. It:

1. Logs in through OIDC as `GitHub_Actions_Plan_Role`, a read-only role that only trusts `pull_request` events. The deploy role still trusts only `main`, so a PR can't push an image or change the Lambda.
2. Runs `terraform init` with the real S3 backend, then `terraform plan -lock=false -detailed-exitcode -out=tfplan`. `-lock=false` means the role never writes to the state bucket.
3. Takes the three variables without defaults (`api_secret_key`, `alert_email`, `cost_anomaly_monitor_arn`) from the GitHub secrets `TF_VAR_API_SECRET_KEY`, `TF_VAR_ALERT_EMAIL` and `TF_VAR_COST_ANOMALY_MONITOR_ARN`. These are a second copy of `terraform.tfvars`: when a value changes, update both, or the plan shows a false change.
4. Posts one comment on the PR, edited on each push (`gh pr comment --edit-last`): the summary line, then the output of `terraform show` (changes only, no refresh lines) inside a collapsible block. The account ID is replaced with `***`, and the plan is cut at 60,000 characters.

Exit code 2 (changes) passes. Only exit code 1 (an error) fails the job, after the comment with the error is posted.

### Apply job

`terraform-apply` runs only on a push to `main`, after `terraform-checks` passes. It uses the `terraform` GitHub Environment (not `Production`, which Vercel created for its own deployments), so it waits until a reviewer approves it in the Actions tab. Then it:

1. Logs in through OIDC as `GitHub_Actions_Apply_Role`. A job with `environment:` gets the OIDC subject `repo:paulobarb/BoxdMetrics:environment:terraform`, and that is the only subject the role trusts. The deploy and plan roles can't be used here, and this role can't be used outside the Environment.
2. Runs `terraform plan -out=tfplan`, then `terraform apply tfplan`, in the same job, with the lock on. A saved plan holds the API key in plain text, so it is never uploaded as an artifact.
3. Uses `concurrency: terraform-apply`, so two merges apply one after the other.

The role reads everything (`ReadOnlyAccess`, same as the plan role) but writes only what this config manages: the state file, the ECR repo, the Lambdas, their log groups, the SNS topic, the alarm, the budget and the anomaly subscription, all by `boxdmetrics-*` name where AWS allows it. It has **no IAM write rights**, so it can't widen its own permissions or any other role's. Two consequences:

- A PR that changes an IAM resource (any role or policy, this one included) fails at apply with `AccessDenied`. Apply those changes by hand from a laptop, like the first creation of this role.
- A PR that adds a new resource type fails the same way until its actions are added to `github_apply_write`, by hand, in the same PR.

The apply job plans again on `main`, so if AWS or `main` changed after the PR comment, the plan it applies can differ. Read the plan in the job log; the approval comes before it, so if the log shows something unexpected, revert on `main`.

The Environment is set up once, in GitHub (repo Settings → Environments → `terraform`): required reviewer = the repo owner, deployment branches = `main` only. The role is created once by hand with `terraform apply` from a laptop, like the plan role.

## Files

| File | Purpose | Main resources |
|------|---------|----------------|
| `main.tf` | Core infrastructure | Lambda, ECR, state bucket, IAM roles |
| `cost.tf` | Cost alerts | Budget, Cost Anomaly subscription |
| `oidc.tf` | GitHub Actions trust | OIDC provider lookup, deploy role and policy, read-only plan role, apply role |
| `providers.tf` | AWS configuration | eu-north-1, provider versions |
| `.tflint.hcl` | tflint config | `terraform` (recommended preset) and `aws` 0.50.0 plugins |
| `.trivyignore` | Accepted Trivy findings | `AWS-0031`, `AWS-0095` and `AWS-0132`, each with its reason (see Known gaps) |
| `kill_switch.tf` | Alarm, SNS topic and kill-switch Lambda | Code in `kill_switch/handler.py` |
| `variables.tf` | Inputs | Environment, memory, secrets |
| `outputs.tf` | Outputs | Function URL, ECR repo, resources |
| `terraform.tfvars` | Real values; local only, not committed | |

## Related documentation

- [Monitoring: Prometheus + Grafana](../monitoring/)
- [Legacy: ECS architecture](../terraform-legacy/)
- [Main README](../../README.md)

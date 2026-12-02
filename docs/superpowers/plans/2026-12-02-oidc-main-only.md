# OIDC Main-Only Trust Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Only workflows on `main` can assume `GitHub_Actions_Role`. The role can't create ECR repositories and reaches only this environment's ECR repository. The docs say so.

**Architecture:** One Terraform file (`infra/terraform/oidc.tf`) changes: the trust policy pins the OIDC `sub` claim to the main ref, and the deploy policy drops one action and uses the managed repository's ARN. Two READMEs follow. No workflow change.

**Tech Stack:** Terraform (AWS provider `~> 6.0`), GitHub Actions OIDC.

**Spec:** `docs/superpowers/specs/2026-12-02-oidc-main-only-design.md`

## Global Constraints

- Branch `fix/oidc-trust-main`. Never commit to `main`. Open a PR at the end.
- Never run `terraform apply`, `destroy`, `plan`, or anything that touches state. Only `fmt` and `validate` (with `init -backend=false`).
- `terraform` isn't installed on the host. Run it through Docker: `docker run --rm -v "$PWD/infra/terraform":/w -w /w hashicorp/terraform:1.9 <args>`. This replaces the spec's "can't run fmt/validate" line. `.terraform/` and `.terraform.lock.hcl` are gitignored.
- Exact `sub` value: `repo:paulobarb/BoxdMetrics:ref:refs/heads/main`.
- No real account IDs or ARNs in any file.
- Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **Deploy from `main` still works after apply.** The `sub` for a `push` to main is exactly `repo:paulobarb/BoxdMetrics:ref:refs/heads/main`, and the job declares no `environment:` (that would change the `sub`). Task 1 Step 3 checks the workflow has no `environment:` key.
2. **The `aud` check survives.** Merging `sub` into the `StringEquals` block must keep `aud = sts.amazonaws.com`. Task 1 Step 3 greps for both.
3. **`StringLike` is gone.** A leftover `StringLike` with the wildcard would still allow any branch, because IAM evaluates all condition operators together. Task 1 Step 3 greps for its absence.
4. **`terraform validate` passes** after removing the now-unused `data "aws_caller_identity"`. Task 1 Step 4.
5. **The ASCII threat-model box stays aligned.** Task 2 Step 2 checks the line width is unchanged.

---

### Task 1: Tighten `oidc.tf`

**Files:**
- Modify: `infra/terraform/oidc.tf`

**Interfaces:**
- Consumes: `aws_ecr_repository.api` (`infra/terraform/main.tf:7`), `aws_lambda_function.api` (unchanged).
- Produces: nothing other tasks reference. The role name `GitHub_Actions_Role` and the policy name are unchanged, so `.github/workflows/backend.yml` still works.

- [ ] **Step 1: Change the trust condition**

Replace the `Condition` block with a single `StringEquals` holding both keys:

```hcl
Condition = {
  StringEquals = {
    "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
    "token.actions.githubusercontent.com:sub" = "repo:paulobarb/BoxdMetrics:ref:refs/heads/main"
  }
}
```

Add a one-line comment above it: only `main` can assume the role, and PRs and other branches get no AWS credentials.

- [ ] **Step 2: Tighten the deploy policy**
  - In `AllowECRUploadScoped`, delete `"ecr:CreateRepository"`.
  - Set its `Resource = aws_ecr_repository.api.arn`.
  - Delete `data "aws_caller_identity" "current" {}` and its comment. It was only used by the old ARN.
  - Tidy the indentation in `terraform fmt` style. The current `Sid = ` lines are misaligned.

- [ ] **Step 3: Static checks**

```bash
grep -c 'StringLike' infra/terraform/oidc.tf                                   # expect 0
grep -c 'repo:paulobarb/BoxdMetrics:ref:refs/heads/main' infra/terraform/oidc.tf  # expect 1
grep -c '"token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"' infra/terraform/oidc.tf  # expect 1
grep -c 'CreateRepository\|api-\*\|aws_caller_identity' infra/terraform/oidc.tf  # expect 0
grep -c 'environment:' .github/workflows/backend.yml                           # expect 0
```

- [ ] **Step 4: Run fmt and validate through Docker**

```bash
docker run --rm -v "$PWD/infra/terraform":/w -w /w hashicorp/terraform:1.9 fmt -check -diff
docker run --rm -v "$PWD/infra/terraform":/w -w /w hashicorp/terraform:1.9 init -backend=false -input=false
docker run --rm -v "$PWD/infra/terraform":/w -w /w hashicorp/terraform:1.9 validate
```

Expected: `fmt` prints nothing and exits 0. `validate` prints `Success! The configuration is valid.` If `fmt` flags files other than `oidc.tf`, leave them alone and report it. If Docker can't pull the image, report that `fmt` and `validate` didn't run.

- [ ] **Step 5: Commit**

```bash
git add infra/terraform/oidc.tf
git commit -m "fix(iam): limit OIDC role trust to main and scope ECR access"
```

### Task 2: Docs match the new trust

**Files:**
- Modify: `README.md:140` (threat model box), `README.md:157-166` (Known gaps)
- Modify: `infra/terraform/README.md:118` (IAM resource table), `infra/terraform/README.md:222`

**Interfaces:**
- Consumes: the behaviour from Task 1 (main-only trust, no `CreateRepository`, single ECR repo).

- [ ] **Step 1: Edit the text**
  - `README.md:140`: `OIDC trust limited to this repository` becomes `OIDC trust limited to the main branch`, with the trailing spaces kept.
  - `README.md` Known gaps: add the bullet `- Any push to \`main\` deploys, with no approval step. Moving the deploy to a GitHub Environment with required reviewers is planned.`
  - `infra/terraform/README.md:118`: `Trust limited to this repository` becomes `Trust limited to the main branch`.
  - `infra/terraform/README.md:222`: becomes `The GitHub Actions role can only be assumed by workflows running on \`main\`. It can push and pull images in this environment's ECR repository and update the code of this one Lambda function. It has no IAM permissions and can't create or delete resources.`

- [ ] **Step 2: Check**

```bash
grep -rn 'limited to this repository\|boxdmetrics-api-\*' README.md infra/terraform/README.md   # expect no output
awk 'NR==139||NR==140{print length($0)}' README.md                                           # expect two equal numbers
```

- [ ] **Step 3: Commit**

```bash
git add README.md infra/terraform/README.md
git commit -m "docs: describe main-only OIDC trust and the deploy approval gap"
```

### Task 3: Open the PR

- [ ] **Step 1:** `git push -u origin fix/oidc-trust-main`, then `gh pr create --base main`. The PR body says what changed, why (any branch could assume the role and deploy to prod), the fmt/validate result, and **"After merge: run `terraform apply` locally in `infra/terraform`. Until then AWS still has the old wildcard trust."** It ends with the Claude Code attribution line.
- [ ] **Step 2:** Watch the PR checks: `gh pr checks --watch`. Expected: all pass. The backend jobs skip because no `src/backend/**` path changed, and the required checks still report.

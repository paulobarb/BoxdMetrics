# OIDC role: trust only the main branch

Date: 2026-12-02 · Size: small change · Status: approved

## Intent

Close a privilege hole now with the smallest change. The trust policy of `GitHub_Actions_Role` (`infra/terraform/oidc.tf`) accepts `repo:paulobarb/BoxdMetrics:*`, so any branch or same-repo PR can assume the role. The workflow only calls `configure-aws-credentials` on `push` (which only fires on `main`), but that check lives in the YAML, and the YAML comes from the branch being run. Whoever controls a branch can edit it, get credentials, push to ECR and update the production Lambda. PRs from forks don't get `id-token` and aren't affected.

## Goals

- Only workflows running on `refs/heads/main` can assume the role.
- The role can't create ECR repositories (Terraform owns `aws_ecr_repository.api`).
- The role reaches only this environment's ECR repository, not every `boxdmetrics-api-*` (which also covers dev).
- The docs say what the code does.

## Non-goals

- GitHub Environments, deploy approvals, splitting the deploy job (Phase 2).
- Workflow changes.
- Trimming the other ECR actions. Some read actions (e.g. `ecr:GetRepositoryPolicy`) may be used when Lambda validates the image, and trimming them untested risks breaking the deploy.

## Anti-goals

- Breaking the deploy from `main`.

## Approaches

- **A: `sub` pinned to main (chosen).** Swap `StringLike` on `repo:paulobarb/BoxdMetrics:*` for `StringEquals` on `repo:paulobarb/BoxdMetrics:ref:refs/heads/main`. One line, no workflow change, deploys from `main` keep working.
- **B: GitHub Environment `Production`.** The `sub` becomes `repo:...:environment:Production`, and the branch restriction lives in the environment's deployment branch policy, which allows an approval gate. It needs the deploy in its own job, because the `build` job also runs on PRs. Deferred to Phase 2.
- **C: keep the wildcard and rely on `if: github.event_name == 'push'`.** Rejected: the guard lives in a file the attacker controls.

## Changes

1. `infra/terraform/oidc.tf`
   - Trust: `StringEquals` with `"token.actions.githubusercontent.com:sub" = "repo:paulobarb/BoxdMetrics:ref:refs/heads/main"`, alongside the existing `aud` check (both in one `StringEquals` block).
   - Policy: remove `ecr:CreateRepository` from `AllowECRUploadScoped`.
   - Policy: `Resource` of `AllowECRUploadScoped` becomes `aws_ecr_repository.api.arn`.
2. `README.md` (threat model box): "OIDC trust limited to this repository" becomes "OIDC trust limited to the main branch". It's the same length, so the box stays aligned.
3. `infra/terraform/README.md`
   - IAM table (`aws_iam_role.github_actions`): "Trust limited to this repository" becomes "Trust limited to the main branch".
   - Line 222: drop "create repositories named `boxdmetrics-api-*` in ECR". It now says the role can push and pull images in this environment's ECR repository only.
4. "Known gaps" in `README.md` (builder's call): add "Any push to `main` deploys, with no approval step (Phase 2: a GitHub Environment)".

## Constraints

- Never run `terraform apply`. The user applies it locally after merge. Until then, the deployed trust is still the wildcard.
- No cost (IAM is free).
- `terraform` isn't installed in the dev environment, so `fmt` and `validate` can't run here. Say so when reporting.
- Branch `fix/oidc-trust-main`, PR to `main`.

## Left to the builder

- Exact wording of the README sentences, within the meaning above.
- Formatting `oidc.tf` by hand in `terraform fmt` style.

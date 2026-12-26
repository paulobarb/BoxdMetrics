# =======================================
# == GitHub OIDC Identity Provider ==
# =======================================

# Lets AWS trust tokens issued by GitHub Actions. Created once outside Terraform, only read here
data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

# ===================================
# == GitHub Actions Deploy IAM Role ==
# ===================================
# Deploy role, used by backend.yml on push to main: push the image, update the Lambda
resource "aws_iam_role" "github_actions" {
  name = "GitHub_Actions_Role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Federated = data.aws_iam_openid_connect_provider.github.arn
        }
        Action = "sts:AssumeRoleWithWebIdentity"
        Condition = {
          StringEquals = {
            "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
            # Only workflows running on the main branch of this repo
            "token.actions.githubusercontent.com:sub" = "repo:paulobarb/BoxdMetrics:ref:refs/heads/main"
          }
        }
      }
    ]
  })
}

# ==========================================
# == Deployment Permissions Policy ==
# ==========================================
# Least privilege: only this ECR repo and this Lambda
resource "aws_iam_role_policy" "github_actions_policy" {
  name = "github-actions-deploy-policy"
  role = aws_iam_role.github_actions.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AllowECRAuth"
        Effect = "Allow"
        Action = [
          "ecr:GetAuthorizationToken"
        ]
        Resource = "*"
      },
      {
        Sid    = "AllowECRUploadScoped"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:GetDownloadUrlForLayer",
          "ecr:GetRepositoryPolicy",
          "ecr:DescribeRepositories",
          "ecr:ListImages",
          "ecr:DescribeImages",
          "ecr:BatchGetImage",
          "ecr:InitiateLayerUpload",
          "ecr:UploadLayerPart",
          "ecr:CompleteLayerUpload",
          "ecr:PutImage"
        ]
        Resource = aws_ecr_repository.api.arn
      },
      {
        Sid    = "AllowLambdaUpdate"
        Effect = "Allow"
        Action = [
          "lambda:UpdateFunctionCode",
          "lambda:GetFunction"
        ]
        Resource = aws_lambda_function.api.arn
      }
    ]
  })
}

# ======================================
# == GitHub Actions ReadOnly IAM Role ==
# ======================================
# Plan role, used by terraform.yml on PRs. Separate from the deploy role,
# so a PR can never push an image or change the Lambda
resource "aws_iam_role" "github_readonly" {
  name = "GitHub_Actions_Plan_Role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Federated = data.aws_iam_openid_connect_provider.github.arn
        }
        Action = "sts:AssumeRoleWithWebIdentity"
        Condition = {
          StringEquals = {
            "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
            # On pull_request events GitHub puts "pull_request" in sub, not the branch
            "token.actions.githubusercontent.com:sub" = "repo:paulobarb/BoxdMetrics:pull_request"
          }
        }
      }
    ]
  })
}

# ==========================================
# == ReadOnly Permissions Policy ==
# ==========================================
# AWS-managed read-only policy: covers new resource types without edits.
# Broader than the plan needs (it can read the state, which holds the API key)
resource "aws_iam_role_policy_attachment" "github_readonly_policy" {
  role       = aws_iam_role.github_readonly.id
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}
# ===================================
# == GitHub Actions Apply IAM Role ==
# ===================================
# Apply role, used by terraform.yml after a merge to main. Trusts only jobs
# in the "production" GitHub Environment, which needs a manual approval
resource "aws_iam_role" "github_apply" {
  name = "GitHub_Actions_Apply_Role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Federated = data.aws_iam_openid_connect_provider.github.arn
        }
        Action = "sts:AssumeRoleWithWebIdentity"
        Condition = {
          StringEquals = {
            "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
            # A job with `environment:` gets this sub instead of the branch one
            "token.actions.githubusercontent.com:sub" = "repo:paulobarb/BoxdMetrics:environment:production"
          }
        }
      }
    ]
  })
}

data "aws_caller_identity" "current" {}

locals {
  # Every resource the app creates starts with this, e.g. boxdmetrics-api-prod
  arn_tail = "${var.aws_region}:${data.aws_caller_identity.current.account_id}"
  prefix   = "${var.project_name}-"
}

# Reads: the refresh before every plan reads every managed resource
resource "aws_iam_role_policy_attachment" "github_apply_read" {
  role       = aws_iam_role.github_apply.id
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# Writes: only the services and names this config manages. No IAM writes at all,
# so the role can never grant itself or any other role more rights. IAM changes
# are applied by hand (infra/terraform/README.md, "Apply job")
resource "aws_iam_role_policy" "github_apply_write" {
  name = "github-actions-apply-policy"
  role = aws_iam_role.github_apply.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "TerraformState"
        Effect = "Allow"
        Action = ["s3:PutObject", "s3:DeleteObject"]
        # The state file and its .tflock
        Resource = "${aws_s3_bucket.terraform_state.arn}/prod/terraform.tfstate*"
      },
      {
        Sid      = "StateBucketSettings"
        Effect   = "Allow"
        Action   = ["s3:PutBucketVersioning", "s3:PutBucketPublicAccessBlock", "s3:PutBucketTagging"]
        Resource = aws_s3_bucket.terraform_state.arn
      },
      {
        Sid    = "Ecr"
        Effect = "Allow"
        Action = [
          "ecr:CreateRepository", "ecr:DeleteRepository", "ecr:PutLifecyclePolicy",
          "ecr:DeleteLifecyclePolicy", "ecr:PutImageTagMutability",
          "ecr:PutImageScanningConfiguration", "ecr:TagResource", "ecr:UntagResource",
          # Lambda may add itself to the repo policy when it creates an image function
          "ecr:SetRepositoryPolicy",
        ]
        Resource = "arn:aws:ecr:${local.arn_tail}:repository/${local.prefix}*"
      },
      {
        Sid    = "Lambda"
        Effect = "Allow"
        Action = [
          "lambda:CreateFunction", "lambda:DeleteFunction", "lambda:UpdateFunctionCode",
          "lambda:UpdateFunctionConfiguration", "lambda:PutFunctionConcurrency",
          "lambda:DeleteFunctionConcurrency", "lambda:AddPermission", "lambda:RemovePermission",
          "lambda:CreateFunctionUrlConfig", "lambda:UpdateFunctionUrlConfig",
          "lambda:DeleteFunctionUrlConfig", "lambda:TagResource", "lambda:UntagResource",
        ]
        Resource = "arn:aws:lambda:${local.arn_tail}:function:${local.prefix}*"
      },
      {
        # The functions need their roles, but the roles' rights can't be changed from here
        Sid      = "PassLambdaRoles"
        Effect   = "Allow"
        Action   = "iam:PassRole"
        Resource = [aws_iam_role.lambda_execution_role.arn, aws_iam_role.kill_switch.arn]
        Condition = {
          StringEquals = { "iam:PassedToService" = "lambda.amazonaws.com" }
        }
      },
      {
        Sid    = "Logs"
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup", "logs:DeleteLogGroup", "logs:PutRetentionPolicy",
          "logs:DeleteRetentionPolicy", "logs:TagResource", "logs:UntagResource", "logs:TagLogGroup",
        ]
        Resource = "arn:aws:logs:${local.arn_tail}:log-group:/aws/lambda/${local.prefix}*"
      },
      {
        Sid    = "Sns"
        Effect = "Allow"
        Action = [
          "sns:CreateTopic", "sns:DeleteTopic", "sns:SetTopicAttributes", "sns:Subscribe",
          "sns:Unsubscribe", "sns:SetSubscriptionAttributes", "sns:TagResource", "sns:UntagResource",
        ]
        Resource = "arn:aws:sns:${local.arn_tail}:${local.prefix}*"
      },
      {
        Sid      = "Alarms"
        Effect   = "Allow"
        Action   = ["cloudwatch:PutMetricAlarm", "cloudwatch:DeleteAlarms", "cloudwatch:TagResource", "cloudwatch:UntagResource"]
        Resource = "arn:aws:cloudwatch:${local.arn_tail}:alarm:${local.prefix}*"
      },
      {
        Sid      = "Budget"
        Effect   = "Allow"
        Action   = ["budgets:ModifyBudget", "budgets:TagResource", "budgets:UntagResource"]
        Resource = "arn:aws:budgets::${data.aws_caller_identity.current.account_id}:budget/${local.prefix}*"
      },
      {
        # Subscription ARNs end in a random ID, not the name, so they can't be scoped by name
        Sid      = "CostAnomalySubscription"
        Effect   = "Allow"
        Action   = ["ce:CreateAnomalySubscription", "ce:UpdateAnomalySubscription", "ce:DeleteAnomalySubscription", "ce:TagResource", "ce:UntagResource"]
        Resource = "*"
      },
    ]
  })
}

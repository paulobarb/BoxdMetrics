# =======================================
# == GitHub OIDC Identity Provider ==
# =======================================

data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

# ===================================
# == GitHub Actions Deploy IAM Role ==
# ===================================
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
resource "aws_iam_role_policy_attachment" "github_readonly_policy" {
  role       = aws_iam_role.github_readonly.id
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}
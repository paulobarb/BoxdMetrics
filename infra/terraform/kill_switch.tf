# ===================
# == KILL SWITCH   ==
# ===================
# Invocation spike -> CloudWatch alarm -> SNS -> Lambda that sets the API's
# reserved concurrency to 0 (every request then gets a 429).
# Reopen it by hand, see the README.

locals {
  kill_switch_invocations_per_5min = 300
}

data "archive_file" "kill_switch" {
  type        = "zip"
  source_file = "${path.module}/kill_switch/handler.py"
  output_path = "${path.module}/kill_switch.zip"
}

resource "aws_cloudwatch_log_group" "kill_switch" {
  name              = "/aws/lambda/${var.project_name}-kill-switch-${var.environment}"
  retention_in_days = 7
}

resource "aws_iam_role" "kill_switch" {
  name = "${var.project_name}-kill-switch-role-${var.environment}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Sid    = "TrustLambda"
      Principal = {
        Service = "lambda.amazonaws.com"
      }
    }]
  })
}

resource "aws_iam_role_policy" "kill_switch" {
  name = "${var.project_name}-kill-switch-policy-${var.environment}"
  role = aws_iam_role.kill_switch.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "lambda:PutFunctionConcurrency"
        Resource = aws_lambda_function.api.arn
      },
      {
        Effect = "Allow"
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "${aws_cloudwatch_log_group.kill_switch.arn}:*"
      }
    ]
  })
}

resource "aws_lambda_function" "kill_switch" {
  function_name    = "${var.project_name}-kill-switch-${var.environment}"
  role             = aws_iam_role.kill_switch.arn
  runtime          = "python3.12"
  handler          = "handler.handler"
  timeout          = 10
  memory_size      = 128
  filename         = data.archive_file.kill_switch.output_path
  source_code_hash = data.archive_file.kill_switch.output_base64sha256

  environment {
    variables = {
      TARGET_FUNCTION = aws_lambda_function.api.function_name
    }
  }

  depends_on = [aws_cloudwatch_log_group.kill_switch]
}

# Not encrypted on purpose: CloudWatch alarms can't publish to a topic encrypted
# with the AWS-managed alias/aws/sns key, and a customer-managed key costs ~$1/month.
resource "aws_sns_topic" "kill_switch" {
  name = "${var.project_name}-kill-switch-${var.environment}"
}

resource "aws_sns_topic_subscription" "kill_switch_lambda" {
  topic_arn = aws_sns_topic.kill_switch.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.kill_switch.arn
}

# The email address must be confirmed once from the inbox.
resource "aws_sns_topic_subscription" "kill_switch_email" {
  topic_arn = aws_sns_topic.kill_switch.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

resource "aws_lambda_permission" "kill_switch_sns" {
  statement_id  = "AllowSNSInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.kill_switch.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.kill_switch.arn
}

resource "aws_cloudwatch_metric_alarm" "api_invocations" {
  alarm_name          = "${var.project_name}-api-invocations-${var.environment}"
  alarm_description   = "API invoked more than ${local.kill_switch_invocations_per_5min} times in 5 minutes: fires the kill switch"
  namespace           = "AWS/Lambda"
  metric_name         = "Invocations"
  dimensions          = { FunctionName = aws_lambda_function.api.function_name }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = local.kill_switch_invocations_per_5min
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.kill_switch.arn]
}

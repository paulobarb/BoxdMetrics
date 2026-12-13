output "ecr_repository_url" {
  description = "The URL of ECR repository"
  value       = aws_ecr_repository.api.repository_url
}

output "lambda_function_name" {
  description = "The name of the deployed Lambda function"
  value       = aws_lambda_function.api.function_name
}

output "live_api_url" {
  description = "The public URL to access your FastAPI backend"
  value       = aws_lambda_function_url.api_url.function_url
}
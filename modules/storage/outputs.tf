output "name" {
  value = var.create_s3_bucket && local.bucket_name != "" ? aws_s3_bucket.csk[0].bucket : ""
}

output "arn" {
  value = var.create_s3_bucket && local.bucket_name != "" ? aws_s3_bucket.csk[0].arn : ""
}

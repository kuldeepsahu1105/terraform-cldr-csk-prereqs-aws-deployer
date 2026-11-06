variable "prefix" { type = string }
variable "aws_region" { type = string }
variable "common_tags" { type = map(string) }
variable "root_path" { type = string }
variable "vpc_id" { type = string }
variable "s3_bucket_arn" { type = string }
variable "efs_file_system_arn" {
  description = "Stack EFS filesystem allowed to receive installer cost tags; empty disables the grant."
  type        = string
  default     = ""
}
variable "route53_public_zone_arn" { type = string }
variable "route53_private_zone_arn" { type = string }
variable "create_iam_user" { type = bool }
variable "create_iam_policies" { type = bool }
variable "iam_additional_name_patterns" { type = list(string) }

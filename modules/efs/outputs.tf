output "id" {
  value = var.create_efs ? aws_efs_file_system.ccf_awc[0].id : ""
}

output "arn" {
  value = var.create_efs ? aws_efs_file_system.ccf_awc[0].arn : ""
}

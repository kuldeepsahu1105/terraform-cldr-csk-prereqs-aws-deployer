output "user_name" {
  value = var.create_iam_user ? aws_iam_user.restricted[0].name : ""
}

output "policy_names" {
  value = var.create_iam_policies ? {
    ccf_restricted_ec2     = aws_iam_policy.ccf_restricted_ec2[0].name
    ccf_restricted_iam     = aws_iam_policy.ccf_restricted_iam[0].name
    ccf_restricted_route53 = aws_iam_policy.ccf_restricted_route53[0].name
    ccf_restricted_s3      = aws_iam_policy.ccf_restricted_s3[0].name
  } : {}
}
output "workload_boundary_arn" {
  description = "Required immutable permissions boundary for installer-created roles."
  value       = var.create_iam_policies ? aws_iam_policy.workload_boundary[0].arn : ""
}

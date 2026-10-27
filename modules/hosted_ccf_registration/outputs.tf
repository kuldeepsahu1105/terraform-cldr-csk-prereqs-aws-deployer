output "handoff" {
  description = "Non-secret hosted CCF handoff metadata. No robot or AWS credential material is returned."
  value = var.enabled ? {
    ccf_url         = var.ccf_url
    ccf_domain      = var.ccf_domain
    credential_name = var.credential_name
    provider        = "aws"
    aws_account_id  = var.aws_account_id
    aws_region      = var.aws_region
    transport_mode  = var.transport_mode
  } : null
}

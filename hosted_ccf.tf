module "hosted_ccf_registration" {
  source = "./modules/hosted_ccf_registration"

  enabled = var.enable_hosted_ccf_registration

  ccf_url                    = var.hosted_ccf_url
  ccf_domain                 = var.hosted_ccf_domain
  robot_access_key           = var.hosted_ccf_robot_access_key
  robot_secret_key           = var.hosted_ccf_robot_secret_key
  credential_name            = var.hosted_ccf_credential_name
  aws_account_id             = var.hosted_ccf_aws_account_id
  aws_region                 = var.hosted_ccf_aws_region != "" ? var.hosted_ccf_aws_region : var.aws_region
  aws_access_key_id          = var.hosted_ccf_aws_access_key_id
  aws_secret_access_key      = var.hosted_ccf_aws_secret_access_key
  transport_mode             = var.hosted_ccf_transport_mode
  transport_command          = var.hosted_ccf_transport_command
}

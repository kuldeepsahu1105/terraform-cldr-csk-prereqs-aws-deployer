variable "prefix" { type = string }
variable "aws_region" { type = string }
variable "common_tags" { type = map(string) }
variable "route53_hosted_zone_arns" { type = list(string) }
variable "vpc_id" { type = string }
variable "public_subnet_id" { type = string }
variable "intra_cluster_security_group_id" { type = string }
variable "root_path" { type = string }
variable "create_bastion" { type = bool }
variable "bastion_instance_type" { type = string }
variable "bastion_use_eip" { type = bool }
variable "bastion_image_name" { type = string }
variable "bastion_image_owner" { type = string }
variable "bastion_ssh_private_key_file" {
  type    = string
  default = null
}
variable "bastion_ssh_allowed_cidrs" { type = list(string) }
variable "bastion_include_current_ip" { type = bool }
variable "bastion_operator_public_ip" { type = string }
variable "bastion_enable_ssm" { type = bool }
variable "bastion_ssm_only" { type = bool }
variable "bastion_require_imdsv2" { type = bool }
variable "bastion_imds_hop_limit" { type = number }
variable "install_ccf_dns_scripts" { type = bool }
variable "ccf_dns_install_user" {
  type = string

  validation {
    condition     = contains(["auto", "root", "ec2-user", "ubuntu"], var.ccf_dns_install_user)
    error_message = "ccf_dns_install_user must be one of: auto, root, ec2-user, ubuntu."
  }
}

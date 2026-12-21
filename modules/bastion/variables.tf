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
variable "bastion_apt_archive_mirrors" {
  type = list(string)
  default = [
    "https://archive.ubuntu.com/ubuntu",
    "https://azure.archive.ubuntu.com/ubuntu",
  ]
  nullable = false

  validation {
    condition = (
      length(distinct(var.bastion_apt_archive_mirrors)) == length(var.bastion_apt_archive_mirrors) &&
      alltrue([for url in var.bastion_apt_archive_mirrors : can(regex("^https?://[A-Za-z0-9][A-Za-z0-9.-]*(:[0-9]+)?(/[A-Za-z0-9._~+%/-]*)?$", url))])
    )
    error_message = "bastion_apt_archive_mirrors must contain distinct HTTP(S) repository URLs without credentials, query strings, whitespace or shell characters."
  }
}
variable "bastion_apt_security_mirrors" {
  type = list(string)
  default = [
    "https://security.ubuntu.com/ubuntu",
    "https://azure.archive.ubuntu.com/ubuntu",
  ]
  nullable = false

  validation {
    condition = (
      length(distinct(var.bastion_apt_security_mirrors)) == length(var.bastion_apt_security_mirrors) &&
      alltrue([for url in var.bastion_apt_security_mirrors : can(regex("^https?://[A-Za-z0-9][A-Za-z0-9.-]*(:[0-9]+)?(/[A-Za-z0-9._~+%/-]*)?$", url))])
    )
    error_message = "bastion_apt_security_mirrors must contain distinct HTTP(S) security repository URLs without credentials, query strings, whitespace or shell characters."
  }
}
variable "bastion_ssh_private_key_file" {
  type    = string
  default = null
}
variable "bastion_enable_http" {
  type        = bool
  description = "Opt in to trusted-CIDR TCP 80 ingress; disabled by default and ignored in SSM-only mode."
  default     = false
  nullable    = false
}
variable "bastion_http01_enabled" {
  type        = bool
  description = "Opt in to public IPv4 TCP 80 for bastion HTTP-01; requires a created, non-SSM-only bastion."
  default     = false
  nullable    = false
}
variable "bastion_ssh_allowed_cidrs" {
  type     = list(string)
  nullable = false
  validation {
    condition = alltrue([
      for cidr in var.bastion_ssh_allowed_cidrs :
      can(cidrhost(cidr, 0)) && try(tonumber(split("/", cidr)[1]) > 0, false)
    ])
    error_message = "Bastion inbound CIDRs must be valid IPv4/IPv6 networks with prefix length greater than zero; 0.0.0.0/0 and ::/0 are forbidden."
  }
  validation {
    condition     = !var.create_bastion || var.bastion_ssm_only || length(var.bastion_ssh_allowed_cidrs) > 0
    error_message = "SSH-enabled bastions require an explicit trusted inbound CIDR list."
  }
}
variable "bastion_include_current_ip" { type = bool }
variable "bastion_operator_public_ip" {
  type = string
  validation {
    condition = var.bastion_operator_public_ip == "" || (
      can(cidrnetmask("${split("/", trimspace(var.bastion_operator_public_ip))[0]}/32")) &&
      (length(split("/", trimspace(var.bastion_operator_public_ip))) == 1 || (length(split("/", trimspace(var.bastion_operator_public_ip))) == 2 && try(split("/", trimspace(var.bastion_operator_public_ip))[1] == "32", false)))
    )
    error_message = "The operator IP must be a valid IPv4 host address, optionally followed by /32."
  }
}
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

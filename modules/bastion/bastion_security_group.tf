# Empty-on-create security group saved-plan source contract v1.
resource "aws_security_group" "bastion" {
  count       = var.create_bastion ? 1 : 0
  name        = local.bastion_sg_name
  description = "SSH, HTTPS, and ACME HTTP access to bastion host [${var.prefix}]"
  vpc_id      = var.vpc_id

  tags = merge(var.common_tags, { Name = local.bastion_sg_name })
  lifecycle {
    precondition {
      condition = !local.bastion_use_ssh || (
        length(local.bastion_allowed_cidrs) > 0 && alltrue([
          for cidr in local.bastion_allowed_cidrs :
          can(cidrhost(cidr, 0)) && try(tonumber(split("/", cidr)[1]) > 0, false)
        ])
      )
      error_message = "Effective bastion inbound CIDRs, including discovered operator IP, must be valid restricted IPv4/IPv6 networks."
    }
  }
}

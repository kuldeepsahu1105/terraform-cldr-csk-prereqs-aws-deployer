# Public HTTP-01 saved-plan source contract v1.
resource "aws_vpc_security_group_ingress_rule" "bastion_http01" {
  count = local.bastion_use_ssh && var.bastion_http01_enabled ? 1 : 0

  security_group_id = aws_security_group.bastion[0].id
  description       = "HTTP for ACME certificate validation"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80

  tags = merge(var.common_tags, { Name = "${local.bastion_sg_name}-http-acme" })
}

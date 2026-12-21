# Empty-on-create security group saved-plan source contract v1.
resource "aws_security_group" "csk" {
  vpc_id      = local.vpc_id
  name        = local.sg_intra_name
  description = "Intra-cluster traffic [${var.prefix}]"

  tags = merge(local.common_tags, { Name = local.sg_intra_name })
}

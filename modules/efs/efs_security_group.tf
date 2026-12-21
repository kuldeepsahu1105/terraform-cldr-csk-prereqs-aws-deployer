# Empty-on-create security group saved-plan source contract v1.
resource "aws_security_group" "efs" {
  count = var.create_efs ? 1 : 0

  name        = "${var.prefix}-ccf-awc-efs-sg"
  description = "EFS NFS access [${var.prefix}]"
  vpc_id      = var.vpc_id

  tags = merge(var.common_tags, {
    Name = "${var.prefix}-ccf-awc-efs-sg"
  })
}

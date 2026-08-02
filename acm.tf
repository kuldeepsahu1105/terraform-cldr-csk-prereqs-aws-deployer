# ------- ACM certificate (optional) -------

resource "aws_acm_certificate" "csk" {
  count = var.create_acm_certificate && var.create_public_hosted_zone ? 1 : 0

  domain_name               = "${var.prefix}.${var.parent_hosted_zone}"
  subject_alternative_names = ["*.${var.prefix}.${var.parent_hosted_zone}"]
  validation_method         = "DNS"

  tags = merge(local.common_tags, {
    Name = "${var.prefix}-csk-acm"
  })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "acm_validation" {
  for_each = var.create_acm_certificate && var.create_public_hosted_zone ? {
    for dvo in aws_acm_certificate.csk[0].domain_validation_options : dvo.domain_name => {
      name   = dvo.resource_record_name
      record = dvo.resource_record_value
      type   = dvo.resource_record_type
    }
  } : {}

  zone_id = aws_route53_zone.public[0].zone_id
  name    = each.value.name
  type    = each.value.type
  ttl     = 60
  records = [each.value.record]
}

resource "aws_acm_certificate_validation" "csk" {
  count = var.create_acm_certificate && var.create_public_hosted_zone ? 1 : 0

  certificate_arn         = aws_acm_certificate.csk[0].arn
  validation_record_fqdns = [for record in aws_route53_record.acm_validation : record.fqdn]
}

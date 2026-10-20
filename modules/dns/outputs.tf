output "public_zone" {
  value = var.create_public_hosted_zone ? {
    id   = aws_route53_zone.public[0].zone_id
    name = aws_route53_zone.public[0].name
  } : null
}

output "public_zone_name_servers" {
  value = var.create_public_hosted_zone ? aws_route53_zone.public[0].name_servers : []
}

output "public_zone_arn" {
  value = var.create_public_hosted_zone ? aws_route53_zone.public[0].arn : ""
}

output "private_zone" {
  value = var.create_private_hosted_zone ? {
    id   = aws_route53_zone.private[0].zone_id
    name = aws_route53_zone.private[0].name
  } : null
}

output "private_zone_arn" {
  value = var.create_private_hosted_zone ? aws_route53_zone.private[0].arn : ""
}

output "acm_certificate_arn" {
  value = var.create_acm_certificate && var.create_public_hosted_zone ? aws_acm_certificate.csk[0].arn : ""
}

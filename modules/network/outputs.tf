output "vpc_id" {
  value = local.vpc_id
}

output "vpc_cidr" {
  value = local.vpc_cidr
}

output "public_subnets" {
  value = {
    for key, subnet in aws_subnet.csk_public : key => {
      id                = subnet.id
      name              = subnet.tags["Name"]
      availability_zone = subnet.availability_zone
    }
  }
}

output "private_subnets" {
  value = {
    for key, subnet in aws_subnet.csk_private : key => {
      id                = subnet.id
      name              = subnet.tags["Name"]
      availability_zone = subnet.availability_zone
    }
  }
}

output "intra_cluster_security_group_id" {
  value = aws_security_group.csk.id
}

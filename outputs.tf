########################################
# VPC
########################################

output "vpc_id" {
  value       = module.network.vpc_id
  description = "VPC ID (created or existing)"
}

output "vpc_cidr" {
  value       = module.network.vpc_cidr
  description = "VPC CIDR block"
}

########################################
# Availability Zones
########################################
/*
output "availability_zones" {
  value       = data.aws_availability_zones.csk.names
  description = "AWS Availability Zones"
}
*/
########################################
# Public Subnets
########################################

output "public_subnets" {
  value = [
    for s in values(module.network.public_subnets) : {
      id   = s.id
      name = s.name
    }
  ]
  description = "Public subnet IDs and names"
}

/*
output "public_subnet_ids" {
  value       = [for s in values(aws_subnet.csk_public) : s.id]
  description = "Public subnet IDs"
}
*/

########################################
# Private Subnets
########################################

output "private_subnets" {
  value = [
    for s in values(module.network.private_subnets) : {
      id   = s.id
      name = s.name
    }
  ]
  description = "Private subnet IDs and names"
}

/*
output "private_subnet_ids" {
  value       = [for s in values(aws_subnet.csk_private) : s.id]
  description = "Private subnet IDs"
}
*/

########################################
# Security Group
########################################

/*
output "intra_cluster_security_group_name" {
  value       = aws_security_group.csk.name
  description = "Intra-cluster security group name"
}

output "intra_cluster_security_group_id" {
  value       = aws_security_group.csk.id
  description = "Intra-cluster security group ID"
}
*/

########################################
# Bastion
########################################

output "bastion_ip" {
  value = module.bastion.ip

  description = "Bastion Server IP address"
}

output "bastion_instance_id" {
  value       = module.bastion.instance_id
  description = "Bastion EC2 instance ID"
}

output "bastion_eip_allocation_id" {
  value       = module.bastion.eip_allocation_id
  description = "Bastion Elastic IP allocation ID; empty when bastion_use_eip is false or the bastion is disabled"
}

output "bastion_ssm_connect_command" {
  value       = module.bastion.ssm_connect_command
  description = "Connect to the bastion via AWS Systems Manager Session Manager"
}

output "bastion_ice_connect_command" {
  value       = module.bastion.ice_connect_command
  description = "Connect to the bastion via EC2 Instance Connect (no local PEM; requires operator ec2-instance-connect:SendSSHPublicKey)"
}
/*
output "bastion_public_ip" {
  value       = var.create_bastion ? aws_instance.bastion[0].public_ip : ""
  description = "Bastion public IP"
}

output "bastion_private_ip" {
  value       = var.create_bastion ? aws_instance.bastion[0].private_ip : ""
  description = "Bastion private IP"
}
*/
output "bastion_keypair_name" {
  value       = module.bastion.keypair_name
  description = "Bastion key pair name"
}

output "bastion_ssh_key_file" {
  value       = module.bastion.ssh_key_file
  description = "Path to the bastion SSH private key file"
}

output "bastion_ssh_login_command" {
  value       = module.bastion.ssh_login_command
  description = "SSH command to log in to the bastion host"
}

output "bastion_allowed_cidrs" {
  value       = module.bastion.allowed_cidrs
  description = "Effective CIDRs allowed for bastion SSH and HTTPS (includes auto-detected operator IP when enabled)"
}

output "bastion_ccf_dns_install_path" {
  value       = module.bastion.ccf_dns_install_path
  description = "Configured CCF DNS toolkit directory on the bastion; empty when the bastion or installation is disabled"
}

########################################
# EFS
########################################

output "efs_id" {
  value       = module.efs.id
  description = "EFS File System ID"
}

########################################
# S3
########################################

output "s3_bucket_name" {
  value       = module.storage.name
  description = "S3 bucket name"
}

output "s3_bucket_arn" {
  value       = module.storage.arn
  description = "S3 bucket ARN"
}

########################################
# IAM
########################################

output "iam_user_name" {
  value       = module.identity.user_name
  description = "Restricted IAM user"
}

output "hosted_ccf_handoff" {
  value       = var.enable_hosted_ccf_registration ? module.hosted_ccf_registration.handoff : null
  description = "Non-secret hosted CCF handoff metadata; robot and AWS credential values are never included"
}

########################################
# Route53 Public Hosted Zone
########################################

output "route53_public_zone" {
  value = module.dns.public_zone

  description = "Public Route53 hosted zone"
}

output "route53_public_zone_name_servers" {
  value = module.dns.public_zone_name_servers

  description = "Name servers for the public hosted zone; use for manual NS delegation when create_parent_ns_delegation is false"
}

########################################
# Route53 Private Hosted Zone
########################################

output "route53_private_zone" {
  value = module.dns.private_zone

  description = "Private Route53 hosted zone"
}

########################################
# IAM Policies
########################################

output "iam_policy_names" {
  value = module.identity.policy_names

  description = "Names of the IAM policies created"
}

output "csk_prereqs_json_file" {
  value       = var.write_csk_prereqs_json ? local_file.csk_prereqs_json[0].filename : ""
  description = "Local path to the generated CSK prerequisites JSON file"
}

output "cost_report_file" {
  value       = var.write_cost_report ? local_file.cost_report[0].filename : ""
  description = "Local path to the generated infrastructure cost estimate report"
}

output "acm_certificate_arn" {
  value       = module.dns.acm_certificate_arn
  description = "ACM certificate ARN for the deployment subdomain"
}
output "iam_workload_boundary_arn" {
  description = "Required boundary for workload role creation; provisioner-only updates."
  value       = module.identity.workload_boundary_arn
}

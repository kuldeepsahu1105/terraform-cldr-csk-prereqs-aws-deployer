output "instance_id" {
  value = var.create_bastion ? aws_instance.bastion[0].id : ""
}

output "public_ip" {
  value = local.bastion_public_ip
}

output "eip_allocation_id" {
  value = local.bastion_use_eip ? aws_eip.bastion[0].id : ""
}

output "private_ip" {
  value = var.create_bastion ? aws_instance.bastion[0].private_ip : ""
}

output "ip" {
  value = var.create_bastion ? (
    local.bastion_public_ip != "" ? local.bastion_public_ip : aws_instance.bastion[0].private_ip
  ) : ""
}

output "keypair_name" {
  value = local.bastion_use_ssh ? aws_key_pair.bastion[0].key_name : ""
}

output "ssh_key_file" {
  value = local.bastion_use_ssh && local.bastion_create_keypair ? local_sensitive_file.bastion_pem_file[0].filename : var.bastion_ssh_private_key_file
}

output "ssh_login_command" {
  value = local.bastion_use_ssh ? "ssh -i ${local.bastion_create_keypair ? local_sensitive_file.bastion_pem_file[0].filename : var.bastion_ssh_private_key_file} ubuntu@${local.bastion_public_ip}" : ""
}

output "ice_connect_command" {
  value = local.bastion_use_ssh ? "aws ec2-instance-connect ssh --instance-id ${aws_instance.bastion[0].id} --region ${var.aws_region} --os-user ubuntu --connection-type standard" : ""
}

output "ssm_connect_command" {
  value = var.create_bastion && var.bastion_enable_ssm ? "aws ssm start-session --target ${aws_instance.bastion[0].id} --region ${var.aws_region}" : ""
}

output "allowed_cidrs" {
  value = local.bastion_use_ssh ? local.bastion_allowed_cidrs : []
}

output "ccf_dns_install_path" {
  value = var.create_bastion && var.install_ccf_dns_scripts ? local.ccf_dns_install_dir : ""
}

# Copyright 2026 Cloudera, Inc.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

locals {
  bastion_name           = "${var.prefix}-csk-bastion"
  bastion_sg_name        = "${var.prefix}-csk-bastion-sg"
  bastion_keypair_name   = "${var.prefix}-csk-bastion-keypair"
  bastion_create_keypair = !var.bastion_ssm_only && var.bastion_ssh_private_key_file == null
  bastion_use_ssh        = var.create_bastion && !var.bastion_ssm_only
  bastion_use_ssm        = var.create_bastion && var.bastion_enable_ssm
  bastion_lookup_operator_ip = var.create_bastion && local.bastion_use_ssh && var.bastion_include_current_ip && length(var.bastion_ssh_allowed_cidrs) > 0 && var.bastion_operator_public_ip == ""
  bastion_operator_ip_cidr = var.create_bastion && local.bastion_use_ssh && var.bastion_include_current_ip && length(var.bastion_ssh_allowed_cidrs) > 0 ? [
    var.bastion_operator_public_ip != "" ? (
      can(regex("/32$", var.bastion_operator_public_ip)) ? var.bastion_operator_public_ip : "${trimspace(var.bastion_operator_public_ip)}/32"
    ) : "${trimspace(data.external.bastion_operator_ip[0].result.ip)}/32"
  ] : []
  bastion_allowed_cidrs = var.create_bastion && local.bastion_use_ssh ? (
    length(var.bastion_ssh_allowed_cidrs) > 0 ? distinct(concat(
      var.bastion_ssh_allowed_cidrs,
      local.bastion_operator_ip_cidr,
    )) : ["0.0.0.0/0"]
  ) : []
  bastion_tool_versions = {
    ansible_core_version = "2.17.8"
    tofu_version         = "1.6.2"
    oras_version         = "1.2.0"
    kubectl_minor        = "1.30"
    clusterctl_version   = "1.9.4"
    kind_version         = "0.26.0"
    yq_version           = "4.44.3"
  }
}

data "external" "bastion_operator_ip" {
  count = local.bastion_lookup_operator_ip ? 1 : 0

  program = ["bash", abspath("${path.module}/files/lookup-operator-public-ip.sh")]
}

data "aws_ami" "bastion" {
  count       = var.create_bastion ? 1 : 0
  most_recent = true
  owners      = [var.bastion_image_owner]

  filter {
    name   = "name"
    values = [var.bastion_image_name]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

resource "tls_private_key" "bastion" {
  count     = local.bastion_use_ssh && local.bastion_create_keypair ? 1 : 0
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "local_sensitive_file" "bastion_pem_file" {
  count                = local.bastion_use_ssh && local.bastion_create_keypair ? 1 : 0
  filename             = "${path.module}/${var.prefix}-bastion-ssh-key.pem"
  file_permission      = "600"
  directory_permission = "700"
  content              = tls_private_key.bastion[0].private_key_pem
}

data "tls_public_key" "bastion" {
  count               = local.bastion_use_ssh ? 1 : 0
  private_key_openssh = local.bastion_create_keypair ? tls_private_key.bastion[0].private_key_openssh : file(abspath(pathexpand(var.bastion_ssh_private_key_file)))
}

resource "aws_key_pair" "bastion" {
  count      = local.bastion_use_ssh ? 1 : 0
  key_name   = local.bastion_keypair_name
  public_key = trimspace(data.tls_public_key.bastion[0].public_key_openssh)

  tags = merge(local.common_tags, {
    Name = local.bastion_keypair_name
  })
}

resource "aws_iam_role" "bastion_ssm" {
  count = local.bastion_use_ssm ? 1 : 0
  name  = "${var.prefix}-csk-bastion-ssm"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "ec2.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })

  tags = merge(local.common_tags, {
    Name = "${var.prefix}-csk-bastion-ssm"
  })
}

resource "aws_iam_role_policy_attachment" "bastion_ssm" {
  count      = local.bastion_use_ssm ? 1 : 0
  role       = aws_iam_role.bastion_ssm[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "bastion_ssm" {
  count = local.bastion_use_ssm ? 1 : 0
  name  = "${var.prefix}-csk-bastion-ssm"
  role  = aws_iam_role.bastion_ssm[0].name

  tags = merge(local.common_tags, {
    Name = "${var.prefix}-csk-bastion-ssm"
  })
}

resource "aws_security_group" "bastion" {
  count       = var.create_bastion ? 1 : 0
  name        = local.bastion_sg_name
  description = "SSH, HTTPS, and ACME HTTP access to bastion host [${var.prefix}]"
  vpc_id      = aws_vpc.csk.id

  tags = merge(local.common_tags, { Name = local.bastion_sg_name })
}

resource "aws_vpc_security_group_ingress_rule" "bastion_ssh" {
  for_each = local.bastion_use_ssh ? toset(local.bastion_allowed_cidrs) : toset([])

  security_group_id = aws_security_group.bastion[0].id
  description       = "SSH from ${each.value}"
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22

  tags = merge(local.common_tags, { Name = "${local.bastion_sg_name}-ssh" })
}

resource "aws_vpc_security_group_ingress_rule" "bastion_https" {
  for_each = local.bastion_use_ssh ? toset(local.bastion_allowed_cidrs) : toset([])

  security_group_id = aws_security_group.bastion[0].id
  description       = "HTTPS from ${each.value}"
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443

  tags = merge(local.common_tags, { Name = "${local.bastion_sg_name}-https" })
}

resource "aws_vpc_security_group_ingress_rule" "bastion_http_acme" {
  count = var.create_bastion ? 1 : 0

  security_group_id = aws_security_group.bastion[0].id
  description       = "HTTP for ACME certificate validation"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80

  tags = merge(local.common_tags, { Name = "${local.bastion_sg_name}-http-acme" })
}

resource "aws_vpc_security_group_egress_rule" "bastion" {
  count             = var.create_bastion ? 1 : 0
  security_group_id = aws_security_group.bastion[0].id
  description       = "Allow all outbound traffic"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"

  tags = merge(local.common_tags, { Name = "${local.bastion_sg_name}-egress" })
}

resource "aws_instance" "bastion" {
  count = var.create_bastion ? 1 : 0

  ami                         = data.aws_ami.bastion[0].id
  instance_type               = var.bastion_instance_type
  user_data                   = templatefile("${path.module}/files/bastion-csk-installer-prereqs.sh.tftpl", local.bastion_tool_versions)
  iam_instance_profile        = local.bastion_use_ssm ? aws_iam_instance_profile.bastion_ssm[0].name : null
  key_name                    = local.bastion_use_ssh ? aws_key_pair.bastion[0].key_name : null
  subnet_id                   = aws_subnet.csk_public["0"].id
  associate_public_ip_address = true

  vpc_security_group_ids = [
    aws_security_group.bastion[0].id,
    aws_security_group.csk.id,
  ]

  root_block_device {
    volume_size           = 20
    volume_type           = "gp3"
    delete_on_termination = true
  }

  dynamic "metadata_options" {
    for_each = var.bastion_require_imdsv2 ? [1] : []

    content {
      http_endpoint               = "enabled"
      http_tokens                 = "required"
      http_put_response_hop_limit = var.bastion_imds_hop_limit
      instance_metadata_tags      = "enabled"
    }
  }

  tags = merge(local.common_tags, {
    Name = local.bastion_name
    Role = "bastion"
  })

  lifecycle {
    precondition {
      condition     = var.create_public_subnet
      error_message = "create_bastion = true requires create_public_subnet = true so that a public subnet exists."
    }
    precondition {
      condition     = !var.bastion_ssm_only || var.bastion_enable_ssm
      error_message = "bastion_ssm_only = true requires bastion_enable_ssm = true."
    }
  }
}

resource "null_resource" "bastion_ready" {
  count = local.bastion_use_ssh ? 1 : 0

  triggers = {
    instance_id = aws_instance.bastion[0].id
  }

  connection {
    type        = "ssh"
    host        = aws_instance.bastion[0].public_ip != "" ? aws_instance.bastion[0].public_ip : aws_instance.bastion[0].private_ip
    user        = "ubuntu"
    private_key = local.bastion_create_keypair ? tls_private_key.bastion[0].private_key_pem : file(abspath(pathexpand(var.bastion_ssh_private_key_file)))
    timeout     = "15m"
  }

  provisioner "remote-exec" {
    inline = [
      "cloud-init status --wait",
      "bash -c 'set -euo pipefail; if ! command -v aws >/dev/null 2>&1; then case \"$(uname -m)\" in x86_64) AWSCLI_ARCH=x86_64 ;; aarch64) AWSCLI_ARCH=aarch64 ;; *) echo \"Unsupported architecture: $(uname -m)\" >&2; exit 1 ;; esac; curl -fsSL \"https://awscli.amazonaws.com/awscli-exe-linux-$${AWSCLI_ARCH}.zip\" -o /tmp/awscliv2.zip; sudo apt-get install -y unzip; unzip -q /tmp/awscliv2.zip -d /tmp; sudo /tmp/aws/install --update; rm -rf /tmp/awscliv2.zip /tmp/aws; fi; aws --version'",
    ]
  }
}

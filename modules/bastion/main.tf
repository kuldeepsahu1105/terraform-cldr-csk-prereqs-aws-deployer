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
  bastion_name           = "${var.prefix}-bastion"
  bastion_sg_name        = "${var.prefix}-csk-bastion-sg"
  bastion_keypair_name   = "${var.prefix}-csk-bastion-keypair"
  bastion_use_eip        = var.create_bastion && var.bastion_use_eip
  bastion_create_keypair = !var.bastion_ssm_only && var.bastion_ssh_private_key_file == null
  bastion_use_ssh        = var.create_bastion && !var.bastion_ssm_only
  bastion_use_ssm        = var.create_bastion && var.bastion_enable_ssm
  bastion_public_ip = var.create_bastion ? (
    local.bastion_use_eip ? aws_eip.bastion[0].public_ip : aws_instance.bastion[0].public_ip
  ) : ""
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
    )) : []
  ) : []
  bastion_tool_versions = {
    ansible_core_version = strcontains(var.bastion_image_name, "26.04") ? "2.20.11" : "2.17.8"
    tofu_version         = "1.6.2"
    oras_version         = "1.2.0"
    kubectl_minor        = "1.30"
    clusterctl_version   = "1.9.4"
    kind_version         = "0.26.0"
    yq_version           = "4.44.3"
  }
  ccf_dns_install_user = var.ccf_dns_install_user == "auto" ? "ubuntu" : var.ccf_dns_install_user
  ccf_dns_home_dir = {
    root     = "/root"
    ec2-user = "/home/ec2-user"
    ubuntu   = "/home/ubuntu"
  }[local.ccf_dns_install_user]
  ccf_dns_install_dir = "${local.ccf_dns_home_dir}/ccf-dns"
  ccf_dns_files = [
    "create-hosted-zones.sh",
    "external-dns-values.example.yaml",
    "sync-awc-core.sh",
    "sync-awc-data-services.sh",
    "sync-private-records.sh",
    "sync-public-records.sh",
    "lib/caddy-reload.sh",
  ]
  ccf_dns_file_install_commands = join("\n", [
    for relative_path in local.ccf_dns_files : format(
      "install -d -m 0755 %q\ncat > %q <<'CCF_DNS_FILE_EOF'\n%s\nCCF_DNS_FILE_EOF\nchmod %s %q",
      dirname("${local.ccf_dns_install_dir}/${relative_path}"),
      "${local.ccf_dns_install_dir}/${relative_path}",
      file("${var.root_path}/scripts/ccf-dns/${relative_path}"),
      endswith(relative_path, ".sh") ? "0755" : "0644",
      "${local.ccf_dns_install_dir}/${relative_path}",
    )
  ])
  ccf_dns_install_script = var.install_ccf_dns_scripts ? (<<-EOT
    log "=== Install CCF DNS toolkit ==="
    CCF_DNS_INSTALL_USER="${local.ccf_dns_install_user}"
    CCF_DNS_INSTALL_DIR="${local.ccf_dns_install_dir}"
    if id "$${CCF_DNS_INSTALL_USER}" >/dev/null 2>&1; then
      ${local.ccf_dns_file_install_commands}
      chown -R "$${CCF_DNS_INSTALL_USER}:$(id -gn "$${CCF_DNS_INSTALL_USER}")" "$${CCF_DNS_INSTALL_DIR}"
      log "CCF DNS toolkit installed at $${CCF_DNS_INSTALL_DIR}"
    else
      log "CCF DNS toolkit skipped: account $${CCF_DNS_INSTALL_USER} does not exist on this AMI"
    fi
  EOT
  ) : ""
  bastion_user_data = templatefile(
    "${var.root_path}/files/bastion-csk-installer-prereqs.sh.tftpl",
    merge(local.bastion_tool_versions, {
      ccf_dns_install_script = local.ccf_dns_install_script
      apt_archive_mirrors    = var.bastion_apt_archive_mirrors
      apt_security_mirrors   = var.bastion_apt_security_mirrors
    })
  )
  bastion_user_data_base64 = base64gzip(local.bastion_user_data)
}

data "external" "bastion_operator_ip" {
  count = local.bastion_lookup_operator_ip ? 1 : 0

  program = ["bash", "${var.root_path}/files/lookup-operator-public-ip.sh"]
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
  filename             = "${var.root_path}/${var.prefix}-bastion-ssh-key.pem"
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

  tags = merge(var.common_tags, {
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

  tags = merge(var.common_tags, {
    Name = "${var.prefix}-csk-bastion-ssm"
  })
}

resource "aws_iam_role_policy_attachment" "bastion_ssm" {
  count      = local.bastion_use_ssm ? 1 : 0
  role       = aws_iam_role.bastion_ssm[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "bastion_route53_read" {
  count = local.bastion_use_ssm ? 1 : 0

  name = "${var.prefix}-csk-bastion-route53-read"
  role = aws_iam_role.bastion_ssm[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([{
      Effect   = "Allow"
      Action   = ["route53:ListHostedZones", "route53:ListHostedZonesByName", "route53:ListHostedZonesByVPC"]
      Resource = "*"
      }], length(var.route53_hosted_zone_arns) == 0 ? [] : [{
      Effect   = "Allow"
      Action   = ["route53:GetHostedZone", "route53:ListResourceRecordSets", "route53:ListTagsForResource"]
      Resource = var.route53_hosted_zone_arns
      }], length(var.route53_hosted_zone_arns) == 0 ? [] : [{
      Effect   = "Allow"
      Action   = ["route53:ChangeResourceRecordSets"]
      Resource = var.route53_hosted_zone_arns
      Condition = {
        "ForAllValues:StringEquals" = {
          "route53:ChangeResourceRecordSetsActions" = ["CREATE", "UPSERT"]
        }
        Null = {
          "route53:ChangeResourceRecordSetsActions" = "false"
        }
      }
      }], length(var.route53_hosted_zone_arns) == 0 ? [] : [{
      Effect   = "Allow"
      Action   = ["route53:ChangeResourceRecordSets"]
      Resource = var.route53_hosted_zone_arns
      Condition = {
        "ForAllValues:StringEquals" = {
          "route53:ChangeResourceRecordSetsActions"     = ["DELETE"]
          "route53:ChangeResourceRecordSetsRecordTypes" = ["AAAA"]
        }
        Null = {
          "route53:ChangeResourceRecordSetsActions"     = "false"
          "route53:ChangeResourceRecordSetsRecordTypes" = "false"
        }
      }
      }], length(var.route53_hosted_zone_arns) == 0 ? [] : [{
      Effect   = "Allow"
      Action   = ["route53:GetChange"]
      Resource = "arn:aws:route53:::change/*"
    }])
  })
}

resource "aws_iam_role_policy" "bastion_elb_discovery" {
  count = local.bastion_use_ssm ? 1 : 0

  name = "${var.prefix}-csk-bastion-elb-discovery"
  role = aws_iam_role.bastion_ssm[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["elasticloadbalancing:DescribeLoadBalancers"]
      Resource = "*"
    }]
  })
}

resource "aws_iam_role_policy" "bastion_ec2_discovery" {
  count = local.bastion_use_ssm ? 1 : 0

  name = "${var.prefix}-csk-bastion-ec2-discovery"
  role = aws_iam_role.bastion_ssm[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["ec2:DescribeInstances"]
      Resource = "*"
    }]
  })
}

resource "aws_iam_instance_profile" "bastion_ssm" {
  count = local.bastion_use_ssm ? 1 : 0
  name  = "${var.prefix}-csk-bastion-ssm"
  role  = aws_iam_role.bastion_ssm[0].name

  depends_on = [aws_iam_role_policy.bastion_route53_read, aws_iam_role_policy.bastion_elb_discovery, aws_iam_role_policy.bastion_ec2_discovery]

  tags = merge(var.common_tags, {
    Name = "${var.prefix}-csk-bastion-ssm"
  })
}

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

resource "aws_vpc_security_group_ingress_rule" "bastion_ssh" {
  for_each = local.bastion_use_ssh ? toset(local.bastion_allowed_cidrs) : toset([])

  security_group_id = aws_security_group.bastion[0].id
  description       = "SSH from ${each.value}"
  cidr_ipv4         = can(cidrnetmask(each.value)) ? each.value : null
  cidr_ipv6         = can(cidrnetmask(each.value)) ? null : each.value
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22

  tags = merge(var.common_tags, { Name = "${local.bastion_sg_name}-ssh" })
}

resource "aws_vpc_security_group_ingress_rule" "bastion_https" {
  for_each = local.bastion_use_ssh ? toset(local.bastion_allowed_cidrs) : toset([])

  security_group_id = aws_security_group.bastion[0].id
  description       = "HTTPS from ${each.value}"
  cidr_ipv4         = can(cidrnetmask(each.value)) ? each.value : null
  cidr_ipv6         = can(cidrnetmask(each.value)) ? null : each.value
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443

  tags = merge(var.common_tags, { Name = "${local.bastion_sg_name}-https" })
}

resource "aws_vpc_security_group_ingress_rule" "bastion_http_acme" {
  for_each = local.bastion_use_ssh && var.bastion_enable_http ? toset(local.bastion_allowed_cidrs) : toset([])

  security_group_id = aws_security_group.bastion[0].id
  description       = "HTTP from trusted operator CIDR"
  cidr_ipv4         = can(cidrnetmask(each.value)) ? each.value : null
  cidr_ipv6         = can(cidrnetmask(each.value)) ? null : each.value
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80

  tags = merge(var.common_tags, { Name = "${local.bastion_sg_name}-http-acme" })
}

resource "aws_vpc_security_group_egress_rule" "bastion" {
  count             = var.create_bastion ? 1 : 0
  security_group_id = aws_security_group.bastion[0].id
  description       = "Allow all outbound traffic"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"

  tags = merge(var.common_tags, { Name = "${local.bastion_sg_name}-egress" })
}

resource "aws_instance" "bastion" {
  count = var.create_bastion ? 1 : 0

  ami                         = data.aws_ami.bastion[0].id
  instance_type               = var.bastion_instance_type
  user_data_base64            = local.bastion_user_data_base64
  iam_instance_profile        = local.bastion_use_ssm ? aws_iam_instance_profile.bastion_ssm[0].name : null
  key_name                    = local.bastion_use_ssh ? aws_key_pair.bastion[0].key_name : null
  subnet_id                   = var.public_subnet_id
  associate_public_ip_address = true
  disable_api_termination     = true

  vpc_security_group_ids = [
    aws_security_group.bastion[0].id,
    var.intra_cluster_security_group_id,
  ]

  root_block_device {
    volume_size           = 20
    volume_type           = "gp3"
    delete_on_termination = false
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

  tags = merge(var.common_tags, {
    Name = local.bastion_name
    Role = "bastion"
  })

  lifecycle {
    # Image and bootstrap changes apply only to newly created bastions.
    ignore_changes  = [ami, user_data_base64]
    prevent_destroy = true

    precondition {
      condition     = length(local.bastion_user_data_base64) < 21848 || (length(local.bastion_user_data_base64) == 21848 && endswith(local.bastion_user_data_base64, "=="))
      error_message = "Compressed bastion user data exceeds the EC2 16 KiB limit; reduce the bootstrap or CCF DNS toolkit payload."
    }
  }
}

resource "aws_eip" "bastion" {
  count  = local.bastion_use_eip ? 1 : 0
  domain = "vpc"

  tags = merge(var.common_tags, {
    Name = "${local.bastion_name}-eip"
  })
}

resource "aws_eip_association" "bastion" {
  count = local.bastion_use_eip ? 1 : 0

  allocation_id = aws_eip.bastion[0].id
  instance_id   = aws_instance.bastion[0].id
}

resource "null_resource" "bastion_ready" {
  count = local.bastion_use_ssh ? 1 : 0

  triggers = {
    instance_id = aws_instance.bastion[0].id
  }

  connection {
    type        = "ssh"
    host        = local.bastion_public_ip != "" ? local.bastion_public_ip : aws_instance.bastion[0].private_ip
    user        = "ubuntu"
    private_key = local.bastion_create_keypair ? tls_private_key.bastion[0].private_key_pem : file(abspath(pathexpand(var.bastion_ssh_private_key_file)))
    timeout     = "15m"
  }

  depends_on = [aws_eip_association.bastion]

  provisioner "remote-exec" {
    inline = [
      "status_rc=0; cloud_init_status=$(cloud-init status --wait 2>&1) || status_rc=$?; printf '%s\\n' \"$cloud_init_status\"; if [ \"$status_rc\" -ne 0 ] && ! printf '%s\\n' \"$cloud_init_status\" | grep -q '^status: done$'; then exit \"$status_rc\"; fi",
      "if ! command -v aws >/dev/null 2>&1; then sudo bash -c 'set -euxo pipefail; case \"$(dpkg --print-architecture)\" in amd64) AWSCLI_ARCH=x86_64 ;; arm64) AWSCLI_ARCH=aarch64 ;; *) echo \"Unsupported architecture: $(dpkg --print-architecture)\" >&2; exit 1 ;; esac; AWSCLI_TMP_DIR=$(mktemp -d); curl -fsSL --retry 5 --retry-all-errors --connect-timeout 15 --max-time 300 \"https://awscli.amazonaws.com/awscli-exe-linux-$AWSCLI_ARCH.zip\" -o \"$AWSCLI_TMP_DIR/awscliv2.zip\"; unzip -q \"$AWSCLI_TMP_DIR/awscliv2.zip\" -d \"$AWSCLI_TMP_DIR\"; \"$AWSCLI_TMP_DIR/aws/install\" --install-dir /usr/local/aws-cli --bin-dir /usr/local/bin --update; rm -rf \"$AWSCLI_TMP_DIR\"'; fi; command -v aws && aws --version",
    ]
  }
}

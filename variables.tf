# Copyright 2025 Cloudera, Inc.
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

## Required deployment identity
### Operators must set prefix and aws_region. All other values in this section have defaults.

variable "prefix" {
  type        = string
  description = "Required deployment prefix for all cloud-provider assets. Use 4-10 characters and keep the same value across related CSK, CCF, and AWC resources."
  validation {
    condition     = length(var.prefix) >= 4 && length(var.prefix) <= 10
    error_message = "Valid length for prefix is between 4-7 characters."
  }
}

variable "aws_region" {
  type        = string
  description = "Required AWS region in which to create or manage resources."
}

variable "owner" {
  type        = string
  description = "Default Owner tag value. It is merged into common tags only when var.tags does not already contain Owner."
  default     = "coe-pse-apac"
}

variable "tags" {
  type        = map(string)
  description = "Common tags applied to resources created by this configuration. An empty map applies only generated/default tags."
  default     = {}
}

## VPC selection
### Choose create mode or reuse mode. existing_vpc_id must be empty in create mode and set in reuse mode.

variable "vpc_name" {
  type        = string
  description = "Optional VPC name override in create mode. Empty uses <prefix>-csk-vpc. Ignored in reuse mode."
  default     = ""
}

variable "create_vpc" {
  type        = bool
  description = "VPC mode selector. True (default) creates a VPC; false reuses existing_vpc_id."
  default     = true
}

variable "existing_vpc_id" {
  type        = string
  description = "Existing VPC ID for reuse mode (for example vpc-0fa61e54400f2c173). Required when create_vpc is false and must remain empty when create_vpc is true."
  default     = ""

  validation {
    condition     = var.create_vpc || var.existing_vpc_id != ""
    error_message = "existing_vpc_id must be set when create_vpc is false."
  }

  validation {
    condition     = !var.create_vpc || var.existing_vpc_id == ""
    error_message = "Leave existing_vpc_id empty when create_vpc is true."
  }
}

variable "vpc_cidr" {
  type        = string
  description = "VPC CIDR block used only in create mode. In reuse mode this value is ignored and the CIDR is read from the existing VPC."
  default     = "10.0.0.0/16"
}

## Private network infrastructure
### Empty names use generated <prefix>-* names. An empty subnet list creates one /24 in the first available AZ.

variable "private_subnet_name" {
  type        = string
  description = "Optional private subnet name override. Empty uses <prefix>-csk-private."
  default     = ""
}

variable "private_subnets" {
  type = list(object({
    name = string
    cidr = string
    az   = string
    tags = map(string)
  }))
  description = "Optional private subnet definitions (name, CIDR, AZ, and additional tags). An empty list creates one /24 subnet in the first available AZ; set explicit entries for custom or multi-AZ layouts."
  default     = []
}

variable "enable_private_subnet_internal_elb_tag" {
  type        = bool
  description = "When true (default), add kubernetes.io/role/internal-elb=1 to private subnets for AWS Load Balancer Controller placement. Set false only when the tag is managed elsewhere."
  default     = true
}

variable "private_route_table_name" {
  type        = string
  description = "Optional private route table name override. Empty uses <prefix>-csk-private."
  default     = ""
}

## Public network infrastructure (optional)
### Enable when there is no VPN or AWS Direct Connect connectivity, or when creating a bastion.
### Disable when private routing is supplied externally and no bastion is needed.

variable "create_public_subnet" {
  type        = bool
  description = "When true, create public subnet infrastructure with an Internet Gateway and NAT Gateway for outbound private-subnet access. Required by create_bastion; false (default) omits public networking."
  default     = false
}

variable "public_subnet_name" {
  type        = string
  description = "Optional public subnet name override. Empty uses <prefix>-csk-public."
  default     = ""
}

variable "public_subnets" {
  type = list(object({
    name = string
    cidr = string
    az   = string
    tags = map(string)
  }))
  description = "Optional public subnet definitions (name, CIDR, AZ, and additional tags). An empty list creates one /24 subnet in the first available AZ when public networking is enabled."
  default     = []
}

variable "enable_public_subnet_elb_tag" {
  type        = bool
  description = "Legacy/tp CSK: kubernetes.io/role/elb=1 on public subnets when create_public_subnet (e2e generated.terraform-tags.auto.tfvars). Cluster-manager CSK / apply-subnet-tags owns role/elb — leave false. Private cluster/* tags come from CSK setup (provider ignore_tags)."
  default     = false
}

variable "public_route_table_name" {
  type        = string
  description = "Optional public route table name override. Empty uses <prefix>-csk-public."
  default     = ""
}

variable "nat_gateway_name" {
  type        = string
  description = "Optional NAT Gateway name override. Empty uses <prefix>-csk-nat."
  default     = ""
}

## Security groups
### Leave optional names empty to use generated <prefix>-* names.

variable "security_group_intra_name" {
  type        = string
  description = "Optional security group name for intra-cluster communication. Empty uses <prefix>-csk-intra."
  default     = ""
}

## Bastion host (optional)
### create_bastion requires public networking. Choose generated-key, existing-key, or SSM-only access.
variable "create_bastion" {
  type        = bool
  description = "When true, create a bastion (SSH jump host) in the first public subnet. Requires create_public_subnet = true; false (default) omits the bastion."
  default     = false

  validation {
    condition     = !var.create_bastion || var.create_public_subnet
    error_message = "create_bastion = true requires create_public_subnet = true."
  }
}

variable "bastion_instance_type" {
  type        = string
  description = "EC2 instance type used only when create_bastion is true."
  default     = "t3.medium"
}

variable "bastion_use_eip" {
  type        = bool
  description = "When true (default), allocate and associate an Elastic IP with the bastion. Set false to use the public IPv4 address assigned to the instance."
  default     = true
}

variable "bastion_image_name" {
  type        = string
  description = "AMI name pattern, including optional wildcards, used to find the newest bastion image owned by bastion_image_owner."
  default     = "ubuntu/images/hvm-ssd-gp3/ubuntu-resolute-26.04-amd64-server-*"
}

variable "bastion_apt_archive_mirrors" {
  type        = list(string)
  description = "Ordered Ubuntu archive repository URLs. Automatic failover defaults to the stock archive followed by Azure. An explicit empty list disables failover."
  default = [
    "https://archive.ubuntu.com/ubuntu",
    "https://azure.archive.ubuntu.com/ubuntu",
  ]
  nullable = false
}

variable "bastion_apt_security_mirrors" {
  type        = list(string)
  description = "Ordered Ubuntu security repository URLs. Automatic failover defaults to the stock security host followed by Azure. An explicit empty list disables failover."
  default = [
    "https://security.ubuntu.com/ubuntu",
    "https://azure.archive.ubuntu.com/ubuntu",
  ]
  nullable = false
}

variable "bastion_image_owner" {
  type        = string
  description = "AWS account ID that owns the bastion AMI. The default is Canonical."
  default     = "099720109477"
}

variable "bastion_ssh_private_key_file" {
  type        = string
  description = "Bastion SSH credential mode: null (default) generates a new RSA key pair and saves it locally; a non-null path reuses that existing private key. Ignored when bastion_ssm_only is true."
  default     = null
}

variable "bastion_enable_http" {
  type        = bool
  description = "Opt in to bastion TCP 80 ingress from trusted CIDRs. Disabled by default; ignored in SSM-only mode. Does not configure application HTTP-01."
  default     = false
  nullable    = false
}

variable "bastion_http01_enabled" {
  type        = bool
  description = "Opt in to public IPv4 TCP 80 for bastion HTTP-01. Requires create_bastion and non-SSM-only mode; does not configure application HTTP-01."
  default     = false
  nullable    = false
}

variable "bastion_ssh_allowed_cidrs" {
  type        = list(string)
  description = "Trusted IPv4/IPv6 CIDRs for bastion inbound TCP 22/443 and optional TCP 80. SSH mode requires a nonempty list. Invalid CIDRs and /0 are rejected; SSM-only creates no bastion ingress."
  default     = []
  nullable    = false

  validation {
    condition = alltrue([
      for cidr in var.bastion_ssh_allowed_cidrs :
      can(cidrhost(cidr, 0)) && try(tonumber(split("/", cidr)[1]) > 0, false)
    ])
    error_message = "Bastion inbound CIDRs must be valid IPv4/IPv6 networks with prefix length greater than zero; 0.0.0.0/0 and ::/0 are forbidden."
  }

  validation {
    condition     = !var.create_bastion || var.bastion_ssm_only || length(var.bastion_ssh_allowed_cidrs) > 0
    error_message = "SSH-enabled bastions require an explicit trusted inbound CIDR list; use bastion_ssm_only=true for no inbound access."
  }
}

variable "iam_approved_role_arns" {
  description = "Exact pre-existing, boundary-protected workload role ARNs approved for IAM edits and PassRole. Empty by default; role creation remains possible with the required stack boundary."
  type        = list(string)
  default     = []
  validation {
    condition = alltrue([
      for arn in var.iam_approved_role_arns :
      can(regex("^arn:[a-z0-9-]+:iam::[0-9]{12}:role/[A-Za-z0-9+=,.@_-]+$", arn))
    ])
    error_message = "Approved roles must be exact, pathless IAM role ARNs without wildcards."
  }
}

variable "bastion_include_current_ip" {
  type        = bool
  description = "When true (default), add the Terraform operator's current public IP (/32) to bastion SSH and HTTPS access. Set false to rely only on bastion_ssh_allowed_cidrs."
  default     = true
}

variable "bastion_operator_public_ip" {
  type        = string
  description = "Optional operator public IPv4 address used instead of live lookup when current-IP inclusion is enabled. Empty performs live lookup; /32 is appended unless a prefix is already present."
  default     = ""
  validation {
    condition = var.bastion_operator_public_ip == "" || (
      can(cidrnetmask("${split("/", trimspace(var.bastion_operator_public_ip))[0]}/32")) &&
      (length(split("/", trimspace(var.bastion_operator_public_ip))) == 1 || (length(split("/", trimspace(var.bastion_operator_public_ip))) == 2 && try(split("/", trimspace(var.bastion_operator_public_ip))[1] == "32", false)))
    )
    error_message = "The operator IP must be a valid IPv4 host address, optionally followed by /32, never a broader CIDR."
  }
}

variable "bastion_enable_ssm" {
  type        = bool
  description = "When true (default), attach AmazonSSMManagedInstanceCore so the bastion can be reached through AWS Systems Manager Session Manager."
  default     = true
}

variable "bastion_ssm_only" {
  type        = bool
  description = "When true, use SSM-only access and omit the SSH key pair and SSH ingress rules. Requires both create_bastion and bastion_enable_ssm; false preserves SSH access."
  default     = false

  validation {
    condition     = !var.bastion_ssm_only || var.bastion_enable_ssm
    error_message = "bastion_ssm_only = true requires bastion_enable_ssm = true."
  }

  validation {
    condition     = !var.bastion_ssm_only || var.create_bastion
    error_message = "bastion_ssm_only = true requires create_bastion = true."
  }
}

variable "bastion_require_imdsv2" {
  type        = bool
  description = "When true, require IMDSv2 (http_tokens = required) on the bastion. False (default) does not require tokens."
  default     = false
}

variable "bastion_imds_hop_limit" {
  type        = number
  description = "Instance metadata response hop limit when IMDSv2 is required. Use 1 (default) for host-only access or 2 when bastion containers must use the instance IAM role through metadata."
  default     = 1

  validation {
    condition     = var.bastion_imds_hop_limit >= 1 && var.bastion_imds_hop_limit <= 64
    error_message = "bastion_imds_hop_limit must be between 1 and 64."
  }
}

variable "bastion_install_ccf_dns_scripts" {
  type        = bool
  description = "When true (default), include the scripts/ccf-dns toolkit in bastion user data and install it under the selected user's home directory. Has no effect when create_bastion is false."
  default     = true
}

variable "bastion_ccf_dns_install_user" {
  type        = string
  description = "Account whose home receives the CCF DNS toolkit: auto follows the module's current Ubuntu SSH/admin user; root, ec2-user, and ubuntu are supported explicit destinations."
  default     = "auto"

  validation {
    condition     = contains(["auto", "root", "ec2-user", "ubuntu"], var.bastion_ccf_dns_install_user)
    error_message = "bastion_ccf_dns_install_user must be one of: auto, root, ec2-user, ubuntu."
  }
}

variable "write_csk_prereqs_json" {
  type        = bool
  description = "When true (default), write local <prefix>-csk-prereqs.json output for downstream CSK/CCF installers; false omits the file."
  default     = true
}

variable "write_cost_report" {
  type        = bool
  description = "Write the legacy incomplete <prefix>-cost-report.txt estimate. For source-traceable JSON/CSV/TXT use make cost-report."
  default     = true
}

variable "cost_use_dynamic_pricing" {
  type        = bool
  description = "When true (legacy default), query AWS Price List API during plan/apply. Requires AWS CLI, jq and pricing:GetProducts. Missing-price fallbacks warn and remain unverified; use make cost-report for source-traceable offline reporting."
  default     = true
}

variable "cost_pricing_region" {
  type        = string
  description = "Deprecated compatibility input, ignored. Legacy static constants are unverified us-east-1 prices; live pricing uses aws_region."
  default     = "us-east-1"
}

variable "cost_assumed_nat_data_gb_month" {
  type        = number
  description = "Monthly NAT Gateway data-processing assumption in GB per NAT, used only for cost estimates."
  default     = 100

  validation {
    condition     = var.cost_assumed_nat_data_gb_month >= 0
    error_message = "cost_assumed_nat_data_gb_month must be >= 0."
  }
}

variable "cost_assumed_efs_storage_gb" {
  type        = number
  description = "EFS Standard storage assumption in GB, used only for monthly cost estimates."
  default     = 50

  validation {
    condition     = var.cost_assumed_efs_storage_gb >= 0
    error_message = "cost_assumed_efs_storage_gb must be >= 0."
  }
}

variable "cost_assumed_s3_storage_gb" {
  type        = number
  description = "S3 Standard storage assumption in GB, used only for monthly cost estimates."
  default     = 100

  validation {
    condition     = var.cost_assumed_s3_storage_gb >= 0
    error_message = "cost_assumed_s3_storage_gb must be >= 0."
  }
}

variable "cost_bastion_hourly_usd" {
  type        = number
  description = "Fallback hourly on-demand Linux cost in USD, used only when the bastion instance type is absent from the built-in price map."
  default     = 0.0416

  validation {
    condition     = var.cost_bastion_hourly_usd >= 0
    error_message = "cost_bastion_hourly_usd must be >= 0."
  }
}

## S3 bucket and teardown safety (optional)
### A created bucket requires a non-empty suffix. Advanced features require bucket create mode.
variable "create_s3_bucket" {
  description = "S3 mode selector. True creates a bucket and requires s3_bucket_name; false (default) omits bucket creation."
  type        = bool
  default     = false

  validation {
    condition     = !var.create_s3_bucket || var.s3_bucket_name != ""
    error_message = "create_s3_bucket = true requires s3_bucket_name to be non-empty."
  }
}

variable "s3_bucket_name" {
  description = "Required non-empty bucket-name suffix in create mode. The final name is lower(<prefix>-<s3_bucket_name>), for example e2etest-ccf-artifacts; empty is valid only when creation is disabled."
  type        = string
  default     = ""
}

variable "s3_bucket_advanced_features" {
  description = "When true in bucket create mode, enable versioning, SSE-S3 encryption, public access blocking, and a noncurrent-version lifecycle rule. False keeps the basic bucket configuration."
  type        = bool
  default     = false

  validation {
    condition     = !var.s3_bucket_advanced_features || (var.create_s3_bucket && var.s3_bucket_name != "")
    error_message = "s3_bucket_advanced_features = true requires create_s3_bucket = true and s3_bucket_name to be set."
  }
}

variable "prereqs_force_destroy" {
  description = "Destructive teardown choice. True allows Terraform to empty Route53 child zones and S3 buckets during destroy; false (default) protects non-empty resources. Enable only for lab teardown or use make prereqs-sweep-dns-s3 explicitly."
  type        = bool
  default     = false
}

variable "create_iam_user" {
  description = "When true, create the restricted <prefix>-csk-ccf-awc IAM user. False (default) omits the user and requires create_iam_policies to remain false."
  type        = bool
  default     = false
}

variable "create_iam_policies" {
  description = "When true, create five restricted IAM policies attached to the generated IAM user plus the protected workload permissions boundary (not attached to that user). Requires create_iam_user; false (default) omits policy creation."
  type        = bool
  default     = false

  validation {
    condition     = !var.create_iam_policies || var.create_iam_user
    error_message = "create_iam_policies = true requires create_iam_user = true."
  }
}

variable "iam_additional_name_patterns" {
  description = "Optional extra IAM/EC2 Name-tag wildcard patterns merged with the default <prefix>-* pattern. An empty list grants only the default name pattern."
  type        = list(string)
  default     = []
}

# ------- Hosted CCF cloud credential registration (optional) -------

variable "enable_hosted_ccf_registration" {
  description = "Enable the isolated hosted CCF cloud-credential registration integration. Default false preserves the normal CSK -> self-managed CCF -> AWC flow."
  type        = bool
  default     = false
}

variable "hosted_ccf_url" {
  description = "Hosted CCF base URL. Required when enable_hosted_ccf_registration is true."
  type        = string
  default     = ""
}

variable "hosted_ccf_domain" {
  description = "Hosted CCF domain or organization. Required when enable_hosted_ccf_registration is true."
  type        = string
  default     = ""
}

variable "hosted_ccf_robot_access_key" {
  description = "Hosted CCF robot user access key."
  type        = string
  default     = ""
  sensitive   = true
}

variable "hosted_ccf_robot_secret_key" {
  description = "Hosted CCF robot user secret key."
  type        = string
  default     = ""
  sensitive   = true
}

variable "hosted_ccf_credential_name" {
  description = "Name for the AWS cloud credential in hosted CCF."
  type        = string
  default     = ""
}

variable "hosted_ccf_aws_account_id" {
  description = "Twelve-digit AWS account ID associated with the hosted CCF credential."
  type        = string
  default     = ""
}

variable "hosted_ccf_aws_region" {
  description = "AWS region associated with the hosted CCF credential. Defaults to aws_region when empty."
  type        = string
  default     = ""
}

variable "hosted_ccf_aws_access_key_id" {
  description = "AWS access key ID for hosted CCF. Required when registration is enabled."
  type        = string
  default     = ""
  sensitive   = true
}

variable "hosted_ccf_aws_secret_access_key" {
  description = "AWS secret access key for hosted CCF. Required when registration is enabled."
  type        = string
  default     = ""
  sensitive   = true
}

variable "hosted_ccf_transport_mode" {
  description = "Hosted CCF transport mode. manual validates a safe handoff; external invokes an operator-supplied executable with secrets in its environment."
  type        = string
  default     = "manual"
}

variable "hosted_ccf_transport_command" {
  description = "Absolute path to an operator-supplied hosted CCF transport executable. Required only for external transport."
  type        = string
  default     = ""
}

variable "create_efs" {
  description = "When true, create <prefix>-ccf-awc-efs and mount targets in all private subnets. False (default) omits EFS."
  type        = bool
  default     = false
}
## Route 53 hosted zones and ACM (optional)
### Public and private zones independently support create or reuse modes. Delegation credentials apply only to public-zone create mode.

variable "parent_hosted_zone" {
  description = "Existing parent public hosted zone used for the generated <prefix>.<parent_hosted_zone> child zone and optional NS delegation."
  type        = string
  default     = "clouderapartners.click"
}

variable "create_public_hosted_zone" {
  description = "Public-zone mode selector. True (default) creates <prefix>.<parent_hosted_zone> and ignores existing_public_hosted_zone_id; false reuses the supplied existing zone ID in IAM policy scope."
  type        = bool
  default     = true
}

variable "create_parent_ns_delegation" {
  description = "When true in public-zone create mode, create NS delegation records in the parent zone. Set false for manual delegation or when current/assumed credentials cannot manage the parent; child name servers are still exported."
  type        = bool
  default     = true

  validation {
    condition     = !var.create_parent_ns_delegation || var.create_public_hosted_zone
    error_message = "create_parent_ns_delegation = true requires create_public_hosted_zone = true."
  }
}

variable "parent_hosted_zone_role_arn" {
  description = "Optional cross-account IAM role ARN for parent-zone NS delegation. Empty uses the current AWS credentials and is appropriate for same-account delegation; non-empty requires public-zone creation and delegation enabled."
  type        = string
  default     = ""

  validation {
    condition     = var.parent_hosted_zone_role_arn == "" || (var.create_public_hosted_zone && var.create_parent_ns_delegation)
    error_message = "parent_hosted_zone_role_arn requires create_public_hosted_zone = true and create_parent_ns_delegation = true."
  }
}

variable "create_acm_certificate" {
  description = "When true in public-zone create mode, request an ACM wildcard certificate for *.<prefix>.<parent_hosted_zone> and create DNS validation records. False (default) omits the certificate."
  type        = bool
  default     = false

  validation {
    condition     = !var.create_acm_certificate || var.create_public_hosted_zone
    error_message = "create_acm_certificate = true requires create_public_hosted_zone = true."
  }
}

variable "create_private_hosted_zone" {
  description = "Private-zone mode selector. True (default) creates <prefix>.<parent_hosted_zone> associated with the VPC and ignores existing_private_hosted_zone_id; false reuses the supplied existing zone ID in IAM policy scope."
  type        = bool
  default     = true
}

variable "existing_public_hosted_zone_id" {
  description = "Public hosted zone ID used in Route53 IAM policy scope only when public-zone creation is disabled. Replace the placeholder in reuse mode; it is ignored in create mode."
  type        = string
  default     = "ZREPLACEPUBLICHOSTEDZONEIDHERE"
}

variable "existing_private_hosted_zone_id" {
  description = "Private hosted zone ID used in Route53 IAM policy scope only when private-zone creation is disabled. Replace the placeholder in reuse mode; it is ignored in create mode."
  type        = string
  default     = "ZREPLACEPRIVATEHOSTEDZONEIDHERE"
}
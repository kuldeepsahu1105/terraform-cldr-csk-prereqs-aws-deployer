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

# ------- Required -------

variable "prefix" {
  type        = string
  description = "Deployment prefix for all cloud-provider assets"
  validation {
    condition     = length(var.prefix) >= 4 && length(var.prefix) <= 10
    error_message = "Valid length for prefix is between 4-7 characters."
  }
}

variable "aws_region" {
  type        = string
  description = "AWS region to deploy resources into"
}

variable "owner" {
  type        = string
  description = "Owner tag value merged into common tags when not set in var.tags"
  default     = "coe-pse-apac"
}

variable "tags" {
  type        = map(string)
  description = "Common tags applied to all resources created by this module"
  default     = {}
}

# ------- VPC -------

variable "vpc_name" {
  type        = string
  description = "VPC name when create_vpc = true"
  default     = ""
}

variable "create_vpc" {
  type        = bool
  description = "When true (default), create a new VPC. When false, deploy subnets and other resources into existing_vpc_id."
  default     = true
}

variable "existing_vpc_id" {
  type        = string
  description = "Existing VPC ID to use when create_vpc = false (e.g. vpc-0fa61e54400f2c173)."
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
  description = "VPC CIDR block when create_vpc = true. Ignored when create_vpc = false (CIDR is read from the existing VPC)."
  default     = "10.0.0.0/16"
}

# ------- Private Network infrastructure -------

variable "private_subnet_name" {
  type        = string
  description = "Private Subnet name prefix"
  default     = ""
}

variable "private_subnets" {
  type = list(object({
    name = string
    cidr = string
    az   = string
    tags = map(string)
  }))
  description = "List of Private Subnet details (name, CIDR, AZ, add'l tags). Defaults to a single /24 subnet in the first available AZ."
  default     = []
}

variable "enable_private_subnet_internal_elb_tag" {
  type        = bool
  description = "Add kubernetes.io/role/internal-elb=1 to private subnets for internal load balancer placement."
  default     = true
}

variable "private_route_table_name" {
  type        = string
  description = "Private Route Table name prefix"
  default     = ""
}

# ------- Public Network infrastructure (optional) -------
# Required when no VPN or AWS DirectConnect connectivity is available.
# Enables bastion host placement and NAT Gateway for private subnet
# outbound internet access (e.g. pulling container images).

variable "create_public_subnet" {
  type        = bool
  description = "Create a public subnet with Internet Gateway and NAT Gateway. Set to true when no VPN or DirectConnect connectivity is available."
  default     = false
}

variable "public_subnet_name" {
  type        = string
  description = "Public Subnet name prefix"
  default     = ""
}

variable "public_subnets" {
  type = list(object({
    name = string
    cidr = string
    az   = string
    tags = map(string)
  }))
  description = "List of Public Subnet details (name, CIDR, AZ, add'l tags). Defaults to a single /24 subnet in the first available AZ."
  default     = []
}

variable "enable_public_subnet_elb_tag" {
  type        = bool
  description = "Legacy/tp CSK: kubernetes.io/role/elb=1 on public subnets when create_public_subnet (e2e generated.terraform-tags.auto.tfvars). Cluster-manager CSK / apply-subnet-tags owns role/elb — leave false. Private cluster/* tags come from CSK setup (provider ignore_tags)."
  default     = false
}

variable "public_route_table_name" {
  type        = string
  description = "Public Route Table name prefix"
  default     = ""
}

variable "nat_gateway_name" {
  type        = string
  description = "NAT Gateway name prefix"
  default     = ""
}

# ------- Security Groups -------

variable "security_group_intra_name" {
  type        = string
  description = "Security Group name for intra-cluster communication"
  default     = ""
}

# ------- Bastion Host (optional) -------
variable "create_bastion" {
  type        = bool
  description = "Create a bastion (SSH jump host) in the first public subnet. Requires create_public_subnet = true."
  default     = false

  validation {
    condition     = !var.create_bastion || var.create_public_subnet
    error_message = "create_bastion = true requires create_public_subnet = true."
  }
}

variable "bastion_instance_type" {
  type        = string
  description = "EC2 instance type for the bastion host"
  default     = "t3.medium"
}

variable "bastion_image_name" {
  type        = string
  description = "AMI name pattern (supports wildcards) used to look up the most recent matching image owned by bastion_image_owner"
  default     = "ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"
}

variable "bastion_image_owner" {
  type        = string
  description = "AWS account ID that owns the bastion AMI (default: Canonical)"
  default     = "099720109477"
}

variable "bastion_ssh_private_key_file" {
  type        = string
  description = "Path to an existing SSH private key file to use for the bastion. Set to null to auto-generate a new RSA key pair and save the private key locally."
  default     = null
}

variable "bastion_ssh_allowed_cidrs" {
  type        = list(string)
  description = "CIDR blocks allowed to reach the bastion on ports 22 (SSH) and 443 (HTTPS). An empty list opens SSH and HTTPS to 0.0.0.0/0."
  default     = []
}

variable "bastion_include_current_ip" {
  type        = bool
  description = "When true, automatically adds the public IP (/32) of the machine running Terraform to bastion SSH and HTTPS allowed CIDRs."
  default     = true
}

variable "bastion_operator_public_ip" {
  type        = string
  description = "Optional operator public IPv4 address. When set, skips live IP lookup (useful behind restrictive networks). /32 is appended automatically unless already present."
  default     = ""
}

variable "bastion_enable_ssm" {
  type        = bool
  description = "Attach an IAM instance profile with AmazonSSMManagedInstanceCore so the bastion is reachable via AWS Systems Manager Session Manager."
  default     = true
}

variable "bastion_ssm_only" {
  type        = bool
  description = "When true, skip SSH key pair and SSH security group rules; access the bastion only via SSM Session Manager (requires bastion_enable_ssm = true)."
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
  description = "When true, require IMDSv2 (http_tokens = required) on the bastion EC2 instance metadata service."
  default     = false
}

variable "bastion_imds_hop_limit" {
  type        = number
  description = "Instance metadata response hop limit when bastion_require_imdsv2 is true. Use 1 for host-only access (default). Use 2 if Docker/Podman containers on the bastion must reach the instance IAM role via metadata."
  default     = 1

  validation {
    condition     = var.bastion_imds_hop_limit >= 1 && var.bastion_imds_hop_limit <= 64
    error_message = "bastion_imds_hop_limit must be between 1 and 64."
  }
}

variable "write_csk_prereqs_json" {
  type        = bool
  description = "Write a local <prefix>-csk-prereqs.json file with key outputs for downstream CSK/CCF installers."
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
  description = "Assumed NAT Gateway data processing volume in GB per month (per NAT) for cost estimates."
  default     = 100

  validation {
    condition     = var.cost_assumed_nat_data_gb_month >= 0
    error_message = "cost_assumed_nat_data_gb_month must be >= 0."
  }
}

variable "cost_assumed_efs_storage_gb" {
  type        = number
  description = "Assumed EFS Standard storage in GB for monthly cost estimates."
  default     = 50

  validation {
    condition     = var.cost_assumed_efs_storage_gb >= 0
    error_message = "cost_assumed_efs_storage_gb must be >= 0."
  }
}

variable "cost_assumed_s3_storage_gb" {
  type        = number
  description = "Assumed S3 Standard storage in GB for monthly cost estimates."
  default     = 100

  validation {
    condition     = var.cost_assumed_s3_storage_gb >= 0
    error_message = "cost_assumed_s3_storage_gb must be >= 0."
  }
}

variable "cost_bastion_hourly_usd" {
  type        = number
  description = "Fallback on-demand Linux hourly USD for the bastion when bastion_instance_type is not in the built-in price map."
  default     = 0.0416

  validation {
    condition     = var.cost_bastion_hourly_usd >= 0
    error_message = "cost_bastion_hourly_usd must be >= 0."
  }
}

# ------- S3 bucket (optional) -------
variable "create_s3_bucket" {
  description = "Flag to determine if an S3 bucket should be created"
  type        = bool
  default     = false

  validation {
    condition     = !var.create_s3_bucket || var.s3_bucket_name != ""
    error_message = "create_s3_bucket = true requires s3_bucket_name to be non-empty."
  }
}

variable "s3_bucket_name" {
  description = "S3 bucket name suffix when create_s3_bucket is true. Final bucket name is lower(<prefix>-<s3_bucket_name>), e.g. e2etest-ccf-artifacts."
  type        = string
  default     = ""
}

variable "s3_bucket_advanced_features" {
  description = "When true and create_s3_bucket is true, enable versioning, SSE-S3 encryption, public access block, and a noncurrent version lifecycle rule on the bucket."
  type        = bool
  default     = false

  validation {
    condition     = !var.s3_bucket_advanced_features || (var.create_s3_bucket && var.s3_bucket_name != "")
    error_message = "s3_bucket_advanced_features = true requires create_s3_bucket = true and s3_bucket_name to be set."
  }
}

variable "prereqs_force_destroy" {
  description = "When true, Terraform may delete non-empty Route53 child zones (all records) and S3 buckets (all objects) on destroy. Default false — safer for shared/stateful stacks; use make prereqs-sweep-dns-s3 or enable this for lab teardown only."
  type        = bool
  default     = false
}

variable "create_iam_user" {
  description = "Flag to determine if an IAM user should be created"
  type        = bool
  default     = false
}

variable "create_iam_policies" {
  description = "Flag to determine if the five IAM policies should be created"
  type        = bool
  default     = false

  validation {
    condition     = !var.create_iam_policies || var.create_iam_user
    error_message = "create_iam_policies = true requires create_iam_user = true."
  }
}

variable "iam_additional_name_patterns" {
  description = "Extra IAM/EC2 Name-tag wildcard patterns merged with the default <prefix>-* pattern."
  type        = list(string)
  default     = []
}

variable "create_efs" {
  description = "Flag to determine if EFS should be created"
  type        = bool
  default     = false
}
# ------- Hosted Zone (optional) -------

variable "parent_hosted_zone" {
  description = "Existing parent public hosted zone to delegate from when create_public_hosted_zone is true"
  type        = string
  default     = "clouderapartners.click"
}

variable "create_public_hosted_zone" {
  description = "Create a public hosted zone <prefix>.<parent_hosted_zone>. When true, existing_public_hosted_zone_id is ignored."
  type        = bool
  default     = true
}

variable "create_parent_ns_delegation" {
  description = "When create_public_hosted_zone is true, create NS delegation records in the parent hosted zone. Set to false when the parent zone is in a different AWS account (or not manageable by these credentials); the child zone is still created and its name servers are exported for manual delegation."
  type        = bool
  default     = true

  validation {
    condition     = !var.create_parent_ns_delegation || var.create_public_hosted_zone
    error_message = "create_parent_ns_delegation = true requires create_public_hosted_zone = true."
  }
}

variable "parent_hosted_zone_role_arn" {
  description = "Optional IAM role ARN to assume in the parent hosted zone AWS account when create_parent_ns_delegation is true. Leave empty when the parent zone is in the same account as this deployment."
  type        = string
  default     = ""

  validation {
    condition     = var.parent_hosted_zone_role_arn == "" || (var.create_public_hosted_zone && var.create_parent_ns_delegation)
    error_message = "parent_hosted_zone_role_arn requires create_public_hosted_zone = true and create_parent_ns_delegation = true."
  }
}

variable "create_acm_certificate" {
  description = "When true and create_public_hosted_zone is true, request an ACM certificate for *.<prefix>.<parent_hosted_zone> with DNS validation records in the public hosted zone."
  type        = bool
  default     = false

  validation {
    condition     = !var.create_acm_certificate || var.create_public_hosted_zone
    error_message = "create_acm_certificate = true requires create_public_hosted_zone = true."
  }
}

variable "create_private_hosted_zone" {
  description = "Create a private hosted zone <prefix>.<parent_hosted_zone> associated with the VPC. When true, existing_private_hosted_zone_id is ignored."
  type        = bool
  default     = true
}

variable "existing_public_hosted_zone_id" {
  description = "Existing public hosted zone ID used in the Route53 IAM policy when create_public_hosted_zone is false. Replace placeholder default with your zone ID, or update the policy manually in the AWS console later."
  type        = string
  default     = "ZREPLACEPUBLICHOSTEDZONEIDHERE"
}

variable "existing_private_hosted_zone_id" {
  description = "Existing private hosted zone ID used in the Route53 IAM policy when create_private_hosted_zone is false. Replace placeholder default with your zone ID, or update the policy manually in the AWS console later."
  type        = string
  default     = "ZREPLACEPRIVATEHOSTEDZONEIDHERE"
}
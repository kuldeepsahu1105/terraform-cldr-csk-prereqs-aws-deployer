# Pre-reqs AWS Network Infrastructure for CSK & CCF setup

Terraform root module that provisions the AWS VPC and supporting infrastructure required to install **Cloudera Service for Kubernetes (CSK)** and **Cloudera Cloud Factory (CCF)**. It builds a production-oriented private network foundation and optionally adds public connectivity, a pre-provisioned bastion workstation, shared storage, DNS zones, backup storage, and scoped IAM credentials.

---

## Table of Contents

- [Overview](#overview)
- [What This Module Provisions](#what-this-module-provisions)
- [Repository Structure](#repository-structure)
- [Architecture](#architecture)
- [Connectivity Models](#connectivity-models)
- [Prerequisites](#prerequisites)
- [Quick Start](#quick-start)
- [Input Variables](#input-variables)
- [Outputs](#outputs)
- [Bastion Host](#bastion-host)
- [IAM Resources](#iam-resources)
- [Route 53 Hosted Zones](#route-53-hosted-zones)
- [Example Configuration](#example-configuration)
- [Provider Requirements](#provider-requirements)
- [Authors](#authors)
- [License](#license)

---

## Overview

This module is the **first deployment step** in a CSK/CCF installation workflow. After `terraform apply`, you pass the exported VPC, subnet, security group, DNS, and credential values into downstream installers such as `csk-cluster-manager` and `ccf-install`.

**Always created**

- VPC with DNS hostnames and DNS resolution enabled
- One or more private subnets (tagged for internal ELB placement)
- Per-subnet private route tables
- Intra-cluster security group (self-referencing ingress for pod/node traffic)

**Created when flags are enabled**

| Flag | Resources |
|---|---|
| `create_public_subnet = true` | Internet Gateway, public subnets, Elastic IPs, NAT Gateways |
| `create_bastion = true` | Ubuntu 24.04 EC2 bastion, SSH key pair, bastion security group |
| `create_efs = true` | Encrypted EFS file system, mount targets, NFS security group |
| `create_s3_bucket = true` | S3 bucket for cluster/CCF artifacts and backups |
| `create_iam_user = true` | Scoped IAM user with locally exported access keys |
| `create_iam_policies = true` | Four CCF/CSK IAM policies attached to the IAM user |
| `create_public_hosted_zone = true` | Delegated public Route 53 hosted zone |
| `create_private_hosted_zone = true` | VPC-associated private Route 53 hosted zone |
| `create_parent_ns_delegation = true` | NS records added to parent zone in same account |

> **Bastion workstation:** When enabled, the bastion is an Ubuntu 24.04 LTS EC2 instance provisioned via cloud-init as a CSK/CCF installer jump host. It ships with **Docker, Podman, Ansible, OpenTofu, ORAS CLI, Flux CLI, kubectl, Helm, k9s, Caddy, AWS CLI v2**, and related prerequisites — ready for use once Terraform completes the cloud-init readiness check.

---

## What This Module Provisions

| Component | File | Description |
|---|---|---|
| **VPC & core networking** | `main.tf` | VPC, public/private subnets, route tables, IGW, NAT Gateways, intra-cluster SG, optional S3 bucket |
| **Bastion host** | `bastion.tf` | EC2 instance, TLS key generation, SSH security group, cloud-init readiness probe |
| **EFS storage** | `efs.tf` | Encrypted file system, NFS security group, mount targets in every private subnet |
| **IAM user & policies** | `iam.tf` | Restricted IAM user, four scoped policies, local credentials CSV |
| **DNS zones** | `hosted_zone.tf` | Public zone with parent NS delegation, private VPC-associated zone |
| **Bastion bootstrap** | `files/bastion-csk-installer-prereqs.sh` | cloud-init script that installs CSK/CCF tooling on the bastion |

---

## Repository Structure

```
terraform-cldr-csk-prereqs-deployer/
├── main.tf                          # VPC, subnets, routing, NAT, intra-cluster SG, S3
├── bastion.tf                       # Bastion EC2, key pair, SSH SG, cloud-init wait
├── efs.tf                           # EFS file system, mount targets, NFS SG
├── iam.tf                           # IAM user, policies, credentials CSV
├── hosted_zone.tf                   # Route 53 public/private hosted zones
├── variables.tf                     # Input variable definitions
├── outputs.tf                       # Exported values for downstream installers
├── provider.tf                      # Terraform and provider version constraints
├── terraform.tfvars.sample          # Annotated example variable values
└── files/
    └── bastion-csk-installer-prereqs.sh   # Bastion cloud-init bootstrap script
```

Sensitive artifacts written locally (excluded by `.gitignore`):

- `<prefix>-bastion-ssh-key.pem` — auto-generated bastion private key
- `<prefix>-iam-credentials.csv` — IAM user access key and secret

---

## Architecture

The diagram below reflects the **current Terraform layout**: always-on core networking in `main.tf`, optional components in dedicated files, and the relationships between AWS resources.

```mermaid
flowchart TB
    subgraph External["External connectivity"]
        Internet(["Internet"])
        VPN(["VPN / DirectConnect"])
    end

    subgraph TFModule["Terraform root module"]
        direction TB
        MAIN["main.tf<br/>VPC · subnets · routing · intra-cluster SG · S3"]
        BASTION_TF["bastion.tf<br/>EC2 · key pair · SSH SG · cloud-init wait"]
        EFS_TF["efs.tf<br/>EFS · NFS SG · mount targets"]
        IAM_TF["iam.tf<br/>IAM user · 4 scoped policies · CSV export"]
        R53_TF["hosted_zone.tf<br/>public zone · private zone · NS delegation"]
    end

    subgraph VPC["AWS VPC (var.vpc_cidr)"]
        direction TB

        subgraph PublicTier["Public tier — optional<br/>(create_public_subnet = true)"]
            IGW["Internet Gateway"]
            PUB["Public subnet(s)<br/>map_public_ip_on_launch = true"]
            NAT["NAT Gateway + EIP<br/>(one per public subnet)"]
            BASTION["Bastion EC2<br/>(create_bastion = true)<br/>bastion SG + intra-cluster SG"]
        end

        subgraph PrivateTier["Private tier — always created"]
            PRIV["Private subnet(s)<br/>tag: kubernetes.io/role/internal-elb=1"]
            INTRA_SG["Intra-cluster security group<br/>self-referencing ingress"]
            WORKERS["CSK / CCF worker nodes<br/>(downstream installers)"]
        end

        subgraph OptionalServices["Optional services"]
            EFS["EFS + mount targets<br/>(create_efs = true)"]
            S3["S3 bucket ccf-{prefix}-{name}<br/>(create_s3_bucket = true)"]
            R53P["Public hosted zone<br/>{prefix}.{parent}"]
            R53V["Private hosted zone<br/>VPC-associated"]
        end
    end

    MAIN --> VPC
    BASTION_TF -.-> BASTION
    EFS_TF -.-> EFS
    IAM_TF -.-> S3
    IAM_TF -.-> R53P
    IAM_TF -.-> R53V
    R53_TF -.-> R53P
    R53_TF -.-> R53V

    Internet --> IGW
    IGW --> PUB
    PUB --> NAT
    NAT -->|"0.0.0.0/0 outbound<br/>(image pulls, etc.)"| PRIV
    BASTION -->|"SSH / kubectl"| WORKERS
    INTRA_SG -.-> WORKERS
    VPN -->|"private routing<br/>(no public tier needed)"| PRIV
    WORKERS --- EFS
    PRIV --- WORKERS
```

### Resource relationships

- **Private subnets** are always created and tagged `kubernetes.io/role/internal-elb=1` for AWS Load Balancer Controller compatibility.
- **NAT Gateways** are created only when `create_public_subnet = true`, one per public subnet. Private route tables receive a default route via NAT when NAT Gateways exist.
- **Bastion** is placed in the first public subnet, carries both the bastion SSH security group and the intra-cluster security group, and can reach private cluster nodes directly.
- **EFS mount targets** are created in every private subnet when `create_efs = true`.
- **IAM policies** scope EC2/ELB operations to the created VPC, IAM operations to `{prefix}-*` roles/policies, Route 53 to the created or referenced zones, and S3 to the created bucket.

---

## Connectivity Models

Choose one model based on how operators and private subnets reach the network.

### Model A — VPN or DirectConnect (private-only)

```hcl
create_public_subnet = false
create_bastion       = false
```

- Only private subnets and the intra-cluster security group are provisioned.
- No Internet Gateway, NAT Gateway, Elastic IPs, or bastion host.
- Routing to and from the VPC is handled by your VPN or DirectConnect gateway.
- Operators connect to the environment over the private network.

### Model B — Public internet access (no VPN/DirectConnect)

```hcl
create_public_subnet = true
create_bastion       = true   # recommended for SSH access and installer tooling
```

- Public subnets, Internet Gateway, and NAT Gateways provide outbound internet for private subnets.
- Bastion host (optional but typical) gives operators SSH access and a pre-built installer workstation.
- Restrict `bastion_ssh_allowed_cidrs` to trusted source addresses.

---

## Prerequisites

| Requirement | Details |
|---|---|
| **IaC runtime** | Terraform `>= 1.3` or OpenTofu `>= 1.6` |
| **AWS credentials** | Environment variables, IAM role, or SSO profile with permissions to create VPC, EC2, EFS, S3, IAM, and Route 53 resources |
| **Parent hosted zone** | Required only when `create_public_hosted_zone = true` and `create_parent_ns_delegation = true`; the parent zone must exist in the **same AWS account** and be manageable by your credentials. For a parent zone in another account, set `create_parent_ns_delegation = false` and delegate manually using `route53_public_zone_name_servers` |
| **Downstream installers** | `csk-cluster-manager` and/or `ccf-install` for the next deployment phase |

---

## Quick Start

### 1. Clone and configure variables

```bash
cp terraform.tfvars.sample terraform.tfvars
```

Edit `terraform.tfvars` with your environment-specific values. See [Input Variables](#input-variables) and [Example Configuration](#example-configuration).

### 2. (Optional) Use a dedicated Terraform workspace

Use workspaces to manage multiple independent deployments from the same code:

```bash
terraform workspace list
terraform workspace new <prefix-or-env-name>
```

### 3. Initialise, plan, and apply

```bash
terraform init
terraform plan
terraform apply
```

### 4. Collect outputs for downstream installers

```bash
terraform output vpc_id
terraform output private_subnets
terraform output bastion_ip                    # when create_bastion = true
terraform output bastion_ssh_login_command     # ready-to-run SSH command
terraform output efs_id                        # when create_efs = true
terraform output s3_bucket_name                # when create_s3_bucket = true
terraform output route53_public_zone           # when create_public_hosted_zone = true
terraform output route53_private_zone          # when create_private_hosted_zone = true
```

Pass these values into `csk-cluster-manager` and `ccf-install` as required by those tools.

---

## Input Variables

### Required

| Variable | Type | Description |
|---|---|---|
| `prefix` | `string` | Deployment prefix for all resources (4–10 characters). **All downstream CSK, CCF, and AWC resources must use this same prefix** — see [IAM Resources](#iam-resources). |
| `aws_region` | `string` | AWS region (e.g. `us-east-1`) |

### General

| Variable | Type | Default | Description |
|---|---|---|---|
| `owner` | `string` | `coe-pse-apac` | Owner tag merged into all resources |
| `tags` | `map(string)` | `{}` | Additional common tags applied to all resources |

### VPC

| Variable | Type | Default | Description |
|---|---|---|---|
| `vpc_cidr` | `string` | `10.0.0.0/16` | VPC CIDR block |
| `vpc_name` | `string` | `<prefix>-csk-vpc` | VPC name override |

### Private networking

| Variable | Type | Default | Description |
|---|---|---|---|
| `private_subnets` | `list(object)` | Single `/24` in first AZ | Private subnet definitions (`name`, `cidr`, `az`, `tags`) |
| `private_subnet_name` | `string` | `<prefix>-csk-private` | Name prefix when auto-generating private subnets |
| `private_route_table_name` | `string` | `<prefix>-csk-private` | Private route table name prefix |
| `security_group_intra_name` | `string` | `<prefix>-csk-intra` | Intra-cluster security group name |

### Public networking *(optional)*

| Variable | Type | Default | Description |
|---|---|---|---|
| `create_public_subnet` | `bool` | `false` | Create public subnets, IGW, and NAT Gateways |
| `public_subnets` | `list(object)` | Single `/24` in first AZ | Public subnet definitions |
| `public_subnet_name` | `string` | `<prefix>-csk-public` | Public subnet name prefix |
| `public_route_table_name` | `string` | `<prefix>-csk-public` | Public route table name prefix |
| `nat_gateway_name` | `string` | `<prefix>-csk-nat` | NAT Gateway name prefix |

### Bastion host *(optional; requires `create_public_subnet = true`)*

| Variable | Type | Default | Description |
|---|---|---|---|
| `create_bastion` | `bool` | `false` | Launch a bastion EC2 instance in the first public subnet |
| `bastion_instance_type` | `string` | `t3.medium` | EC2 instance type |
| `bastion_image_name` | `string` | Ubuntu 24.04 Noble AMI pattern | AMI name filter (wildcards supported) |
| `bastion_image_owner` | `string` | `099720109477` | AMI owner account (Canonical) |
| `bastion_ssh_private_key_file` | `string` | `null` | Path to existing private key; `null` auto-generates RSA 4096-bit key |
| `bastion_ssh_allowed_cidrs` | `list(string)` | `[]` | Source CIDRs for ports 22 and 443; empty list opens both to `0.0.0.0/0` |
| `bastion_include_current_ip` | `bool` | `true` | Auto-add the public IP of the machine running Terraform to SSH/HTTPS allowed CIDRs |
| `bastion_operator_public_ip` | `string` | `""` | Set manually to skip live IP lookup when corporate network blocks lookup endpoints |
| `bastion_enable_ssm` | `bool` | `true` | Attach SSM instance profile for Session Manager access |
| `bastion_ssm_only` | `bool` | `false` | Skip SSH key/rules; use SSM only (requires `bastion_enable_ssm = true`) |
| `bastion_require_imdsv2` | `bool` | `false` | Require IMDSv2 on the bastion instance metadata service |
| `bastion_imds_hop_limit` | `number` | `1` | Metadata hop limit when IMDSv2 is enabled; use `2` if containers need instance-role credentials |

### S3 bucket *(optional)*

| Variable | Type | Default | Description |
|---|---|---|---|
| `create_s3_bucket` | `bool` | `false` | Create an S3 bucket for cluster/CCF backups |
| `s3_bucket_name` | `string` | `""` | Bucket suffix; final name is `ccf-<prefix>-<name>` |

### IAM *(optional)*

| Variable | Type | Default | Description |
|---|---|---|---|
| `create_iam_user` | `bool` | `false` | Create IAM user `<prefix>-csk-ccf-awc-restricted` and export credentials CSV |
| `create_iam_policies` | `bool` | `false` | Create and attach four scoped IAM policies to the user |
| `iam_additional_name_patterns` | `list(string)` | `[]` | Extra wildcard name patterns beyond the default `<prefix>-*` |

### EFS *(optional)*

| Variable | Type | Default | Description |
|---|---|---|---|
| `create_efs` | `bool` | `false` | Create encrypted EFS with mount targets in all private subnets |

### Route 53 hosted zones *(optional)*

| Variable | Type | Default | Description |
|---|---|---|---|
| `parent_hosted_zone` | `string` | `clouderapartners.click` | Parent domain used to form `<prefix>.<parent_hosted_zone>` |
| `create_public_hosted_zone` | `bool` | `true` | Create `<prefix>.<parent>` public zone |
| `create_parent_ns_delegation` | `bool` | `true` | Auto-create NS records in the parent zone (same AWS account only) |
| `create_private_hosted_zone` | `bool` | `true` | Create `<prefix>.<parent>` private zone associated with the VPC |
| `existing_public_hosted_zone_id` | `string` | placeholder | Used in Route 53 IAM policy when `create_public_hosted_zone = false` |
| `existing_private_hosted_zone_id` | `string` | placeholder | Used in Route 53 IAM policy when `create_private_hosted_zone = false` |

---

## Outputs

| Output | Condition | Description |
|---|---|---|
| `vpc_id` | always | VPC ID |
| `vpc_cidr` | always | VPC CIDR block |
| `public_subnets` | `create_public_subnet = true` | List of `{ id, name }` for public subnets |
| `private_subnets` | always | List of `{ id, name }` for private subnets |
| `bastion_ip` | `create_bastion = true` | Public or private IP of the bastion |
| `bastion_keypair_name` | `create_bastion = true` | EC2 key pair name |
| `bastion_ssh_key_file` | `create_bastion = true` | Path to the SSH private key file |
| `bastion_ssh_login_command` | `create_bastion = true` | Ready-to-run SSH command |
| `efs_id` | `create_efs = true` | EFS file system ID |
| `s3_bucket_name` | `create_s3_bucket = true` | S3 bucket name |
| `s3_bucket_arn` | `create_s3_bucket = true` | S3 bucket ARN |
| `iam_user_name` | `create_iam_user = true` | Restricted IAM user name |
| `iam_policy_names` | `create_iam_policies = true` | Map of EC2, IAM, Route 53, and S3 policy names |
| `route53_public_zone` | `create_public_hosted_zone = true` | `{ id, name }` for the public zone |
| `route53_public_zone_name_servers` | `create_public_hosted_zone = true` | Name servers for manual NS delegation |
| `route53_private_zone` | `create_private_hosted_zone = true` | `{ id, name }` for the private zone |

### Example output

```bash
Outputs:

vpc_id = "vpc-0177f94dcc0cf042e"
vpc_cidr = "10.0.0.0/16"

private_subnets = [
  {
    "id" = "subnet-00e74f7392aab52a2"
    "name" = "phnxai-csk-private-01"
  },
]
public_subnets = [
  {
    "id" = "subnet-00c50c604bebaf19d"
    "name" = "phnxai-csk-public-01"
  },
]

bastion_ip = "44.204.213.215"
bastion_keypair_name = "phnxai-csk-bastion-keypair"
bastion_ssh_key_file = "./phnxai-bastion-ssh-key.pem"
bastion_ssh_login_command = "ssh -i ./phnxai-bastion-ssh-key.pem ubuntu@44.204.213.215"

efs_id = "fs-08d0078da18b6d50a"

iam_user_name = "phnxai-csk-ccf-awc-restricted"
iam_policy_names = tomap({
  "ccf_restricted_ec2" = "ccf-restricted-phnxai-ec2-policy"
  "ccf_restricted_iam" = "ccf-restricted-phnxai-iam-policy"
  "ccf_restricted_route53" = "ccf-restricted-phnxai-route53-policy"
  "ccf_restricted_s3" = "ccf-restricted-phnxai-s3-policy"
})

s3_bucket_name = "ccf-phnxai-ccf-artifacts"
s3_bucket_arn = "arn:aws:s3:::ccf-phnxai-ccf-artifacts"

route53_private_zone = {
  "id" = "Z0EXAMPLEPRIVATE1"
  "name" = "phnxai.clouderapartners.click"
}
route53_public_zone = {
  "id" = "Z0EXAMPLEPUBLIC01"
  "name" = "phnxai.clouderapartners.click"
}
```

---

## Bastion Host

When `create_bastion = true`, Terraform launches an Ubuntu 24.04 LTS EC2 instance in the first public subnet. The instance is bootstrapped by `files/bastion-csk-installer-prereqs.sh.tftpl` and Terraform waits for cloud-init to finish (up to 15 minutes) via a `null_resource` SSH probe that also verifies AWS CLI v2 installation.

### Pre-installed tooling

| Tool | Version / source |
|---|---|
| Docker CE | Latest from Docker apt repository; `ubuntu` user in `docker` group |
| Podman | Latest from Ubuntu apt repository; `ubuntu` user added to `podman` group when present |
| Ansible Core | `2.17.8` in shared venv at `/opt/csk-venv` (group `csk`, mode `2774`) |
| Ansible collections | `ansible.posix`, `ansible.utils`, `ansible.netcommon`, `community.general`, `kubernetes.core`, `community.kubernetes` |
| OpenTofu | `1.6.2` |
| ORAS CLI | `1.2.0` |
| Flux CLI | Latest via official install script |
| kubectl | `1.30` from Kubernetes apt repository |
| Helm | Latest Helm 3 via official `get-helm-3` install script |
| k9s | Latest GitHub release |
| Caddy | Latest from Caddy apt repository |
| AWS CLI v2 | Installed by Terraform readiness probe after cloud-init |

The shared Python venv is auto-activated for the `ubuntu` user on login via `~/.bashrc`.

### Bootstrap logs

User-data output is persisted on the bastion so you can review it after provisioning:

| Log file | Contents |
|---|---|
| `/var/log/csk-bastion-userdata.log` | Full CSK bootstrap script output (timestamped); written by this module |
| `/var/log/cloud-init-output.log` | Default cloud-init capture of all user-data stdout/stderr |
| `/var/log/cloud-init.log` | cloud-init internal execution log |

Check bootstrap status and logs after SSH or SSM access:

```bash
cloud-init status
sudo tail -f /var/log/csk-bastion-userdata.log
sudo less /var/log/cloud-init-output.log
```

If provisioning fails, these files show which install step failed without re-running the instance.

### SSH access

Use the generated key or the ready-made output command:

```bash
terraform output -raw bastion_ssh_login_command
# or
ssh -i <prefix>-bastion-ssh-key.pem ubuntu@$(terraform output -raw bastion_ip)
```

### Security groups

The bastion is attached to:

1. **Bastion SG** — ingress rules:
   - **22 (SSH)** and **443 (HTTPS)** from `bastion_ssh_allowed_cidrs` (or `0.0.0.0/0` when the list is empty), plus your current public IP when `bastion_include_current_ip = true` and CIDRs are specified (set `bastion_operator_public_ip` manually if live lookup fails)
   - **80 (HTTP)** open to `0.0.0.0/0` for ACME HTTP-01 certificate validation (Caddy)
2. **Intra-cluster SG** — allows communication with private CSK/CCF nodes

### Caddy configuration

The bastion main Caddyfile is configured to load site definitions modularly:

```
import /etc/caddy/Caddyfile.d/*.caddyfile
```

Add individual site configs under `/etc/caddy/Caddyfile.d/` on the bastion (e.g. `myapp.caddyfile`).

### IMDSv2 (instance metadata hardening)

EC2 exposes instance metadata at `169.254.169.254` (IAM role credentials, user-data, etc.). **IMDSv1** allowed simple unauthenticated reads; **IMDSv2** requires a session token first, which mitigates many SSRF credential-theft attacks.

| Variable | Default | Purpose |
|---|---|---|
| `bastion_require_imdsv2` | `false` | When `true`, sets `http_tokens = required` so only IMDSv2 is accepted |
| `bastion_imds_hop_limit` | `1` | Limits how many network hops may reach metadata; see below |

#### Impact on usage

**No change** for normal operator workflows when enabled:

- `terraform apply`, SSH, SSM Session Manager, AWS CLI v2 on the **host**, cloud-init, kubectl, Helm, Ansible, and OpenTofu continue to work (modern AWS tooling supports IMDSv2).

**Possible change** in these cases:

| Scenario | With `bastion_imds_hop_limit = 1` (default) | Workaround |
|---|---|---|
| Legacy scripts using plain `curl http://169.254.169.254/...` without a token | Fails when IMDSv2 is required | Update script to use IMDSv2 or AWS CLI/SDK |
| **Docker/Podman containers** that expect the **instance IAM role** via metadata | Usually **cannot** reach metadata from inside the container | Set `bastion_imds_hop_limit = 2`, or pass credentials into the container explicitly |
| AWS tools run **on the bastion host** (not in a container) | Works | — |

The bastion SSM IAM role is intended for Session Manager and host-level AWS CLI use. If CSK/CCF install steps run **inside Docker/Podman** and rely on inheriting the EC2 instance profile through metadata, either keep `bastion_require_imdsv2 = false` or set `bastion_imds_hop_limit = 2` and accept the slightly wider metadata exposure to containers.

Enabling or changing IMDS settings **replaces the bastion instance** on the next `terraform apply`.

```hcl
# Recommended when containers need instance-role credentials:
bastion_require_imdsv2  = true
bastion_imds_hop_limit  = 2

# Maximum host-only hardening (containers cannot use instance metadata):
bastion_require_imdsv2  = true
bastion_imds_hop_limit  = 1
```

---

## IAM Resources

When `create_iam_user = true` and `create_iam_policies = true`, the module creates:

> **Important — consistent prefix required:** The restricted IAM user can only manage IAM roles, policies, instance profiles, and EC2 instances whose **names start with `<prefix>-`**. You must ensure that **all** resources created by downstream CSK, CCF, and AWC installers use the **same `prefix`** value defined here (e.g. `phnxai-csk-vpc`, `phnxai-awc-proj-1-1-kubernetes-node`). If a project, cluster, or instance is created with a different name prefix, IAM operations such as `iam:CreateRole` or `ec2:RunInstances` will fail with **AccessDenied**. Use `iam_additional_name_patterns` only when you intentionally need names outside `<prefix>-*`.

| Resource | Name / location |
|---|---|
| IAM user | `<prefix>-csk-ccf-awc-restricted` |
| Credentials file | `<prefix>-iam-credentials.csv` (mode `0600`, gitignored) |
| EC2/ELB policy | `ccf-restricted-<prefix>-ec2-policy` — scoped EC2, ELB, EFS describe, and pricing actions within the VPC |
| IAM policy | `ccf-restricted-<prefix>-iam-policy` — role/policy/instance-profile management for `<prefix>-*` resources (plus AWS managed policy attach) |
| Route 53 policy | `ccf-restricted-<prefix>-route53-policy` — change records in created or referenced hosted zones |
| S3 policy | `ccf-restricted-<prefix>-s3-policy` — list/read/write/delete on the created S3 bucket |

> **Security warning:** `<prefix>-iam-credentials.csv` contains long-lived AWS access keys. Never commit it to version control. It is excluded by `.gitignore`.

When hosted zones are not created by this module, set `existing_public_hosted_zone_id` and `existing_private_hosted_zone_id` so the Route 53 IAM policy references your pre-existing zones.

---

## Route 53 Hosted Zones

| Zone | Condition | DNS name | Notes |
|---|---|---|---|
| Public | `create_public_hosted_zone = true` | `<prefix>.<parent_hosted_zone>` | Child zone created in the deployment account |
| Private | `create_private_hosted_zone = true` | `<prefix>.<parent_hosted_zone>` | Associated with the VPC; resolves only inside the VPC |

Both zones share the same DNS name but serve different scopes (internet-facing vs VPC-internal).

### Parent zone delegation (same account vs different account)

Public zone delegation depends on where the **parent** hosted zone (`parent_hosted_zone`, e.g. `clouderapartners.click`) lives:

| Scenario | `create_parent_ns_delegation` | What Terraform does |
|---|---|---|
| Parent zone in the **same AWS account** | `true` (default) | Looks up the parent zone, creates the child zone, and adds NS records automatically |
| Parent zone in a **different AWS account** | `false` | Creates the child zone only; you add NS records in the parent account manually |
| No automatic delegation desired | `false` | Same as cross-account — use exported name servers |

When `create_parent_ns_delegation = false`, after `terraform apply` retrieve the name servers:

```bash
terraform output route53_public_zone_name_servers
```

Then, in the AWS account that owns the parent zone, create an **NS** record set for `<prefix>.<parent_hosted_zone>` pointing to those four name servers. Example for prefix `phnxai`:

```
phnxai.clouderapartners.click  NS  ns-1234.awsdns-12.org
                               NS  ns-567.awsdns-34.net
                               NS  ns-890.awsdns-56.co.uk
                               NS  ns-123.awsdns-78.com
```

> **Note:** The private hosted zone is always created in the deployment VPC and does not require parent-zone delegation. Only the public zone needs NS records in the parent domain for internet resolution.

### Example: parent zone in a different AWS account

```hcl
prefix                   = "phnxai"
parent_hosted_zone       = "clouderapartners.click"
create_public_hosted_zone  = true
create_parent_ns_delegation = false   # parent zone managed elsewhere
create_private_hosted_zone = true
```

---

## Example Configuration

Full deployment with public connectivity, bastion, storage, IAM, and DNS:

```hcl
prefix     = "csk01"
aws_region = "us-east-1"

tags = {
  Owner = "my-team"
}

vpc_cidr = "10.0.0.0/16"

create_public_subnet = true

private_subnets = [
  { name = "csk01-csk-private-01", cidr = "10.0.1.0/24", az = "us-east-1a", tags = {} },
  { name = "csk01-csk-private-02", cidr = "10.0.2.0/24", az = "us-east-1b", tags = {} },
]

create_bastion               = true
bastion_ssh_private_key_file = null
bastion_ssh_allowed_cidrs    = ["203.0.113.10/32"]

create_s3_bucket = true
s3_bucket_name   = "cluster-backup"

create_iam_user     = true
create_iam_policies = true

create_efs = true

parent_hosted_zone           = "clouderapartners.click"
create_public_hosted_zone    = true
create_parent_ns_delegation  = true    # set false if parent zone is in another AWS account
create_private_hosted_zone   = true
```

Private-only deployment (VPN/DirectConnect):

```hcl
prefix     = "csk01"
aws_region = "us-east-1"
vpc_cidr   = "10.10.0.0/16"

create_public_subnet = false
create_bastion       = false

private_subnets = [
  { name = "csk01-csk-private-01", cidr = "10.10.1.0/24", az = "us-east-1a", tags = {} },
  { name = "csk01-csk-private-02", cidr = "10.10.2.0/24", az = "us-east-1b", tags = {} },
]
```

---

## Provider Requirements

| Provider | Version |
|---|---|
| `hashicorp/aws` | `>= 5.0.0` |
| `hashicorp/tls` | `>= 4.0` |
| `hashicorp/local` | `>= 2.4` |
| `hashicorp/null` | `>= 3.0` |

---

## Authors

- **Kuldeep Sahu** — [ksahu@cloudera.com](mailto:ksahu@cloudera.com)
- **Yash Gulati** — [ygulati@cloudera.com](mailto:ygulati@cloudera.com)

Additional credits to **Jim Enright** ([jenright@cloudera.com](mailto:jenright@cloudera.com)) for baseline code and foundational ideas.

---

## License

Copyright 2025 Cloudera, Inc. Licensed under the [Apache License, Version 2.0](https://www.apache.org/licenses/LICENSE-2.0).

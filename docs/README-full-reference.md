# Pre-reqs AWS Network Infrastructure for CSK & CCF setup

> **Reference copy:** Detailed documentation preserved from before the README restructure. For the streamlined getting-started guide, see [README.md](../README.md).

Terraform root module that provisions the AWS VPC and supporting infrastructure required to install **Cloudera Service for Kubernetes (CSK)** and **Cloudera Cloud Factory (CCF)**. It builds a production-oriented private network foundation and optionally adds public connectivity, a pre-provisioned bastion workstation, shared storage, DNS zones, backup storage, and scoped IAM credentials.

---

## Table of Contents

- [Overview](#overview)
- [What This Module Provisions](#what-this-module-provisions)
- [Repository Structure](#repository-structure)
- [Architecture](#architecture)
- [Connectivity Models](#connectivity-models)
- [Existing VPC Mode](#existing-vpc-mode)
- [Variable Dependencies and Conditional Logic](#variable-dependencies-and-conditional-logic)
- [Prerequisites](#prerequisites)
- [Pre-run Configuration Checklist](#pre-run-configuration-checklist)
- [Quick Start](#quick-start)
- [Input Variables](#input-variables)
- [Outputs](#outputs)
- [Bastion Host](#bastion-host)
- [IAM Resources](#iam-resources)
- [Route 53 Hosted Zones](#route-53-hosted-zones)
- [Example Configuration](#example-configuration)
- [CSK Prerequisites JSON](#csk-prerequisites-json)
- [Cost Estimate Report](#cost-estimate-report)
- [Developer Tooling](#developer-tooling)
- [Optional Helper Scripts](#optional-helper-scripts-scripts)
- [Provider Requirements](#provider-requirements)
- [Authors](#authors)
- [License](#license)

---

## Overview

This module is the **first deployment step** in a CSK/CCF installation workflow. After `terraform apply`, you pass the exported VPC, subnet, security group, DNS, and credential values into downstream installers such as `csk-cluster-manager` and `ccf-install`.

**Always created**

- VPC with DNS hostnames and DNS resolution enabled — **or** use an existing VPC when `create_vpc = false`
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
| `s3_bucket_advanced_features = true` | S3 versioning, SSE-S3 encryption, public access block, noncurrent-version lifecycle |
| `create_iam_user = true` | Scoped IAM user with locally exported access keys |
| `create_iam_policies = true` | Five CCF/CSK IAM policies attached to the IAM user |
| `enable_hosted_ccf_registration = true` | Hosted CCF AWS credential handoff or verified pluggable transport |
| `create_public_hosted_zone = true` | Delegated public Route 53 hosted zone |
| `create_private_hosted_zone = true` | VPC-associated private Route 53 hosted zone |
| `create_parent_ns_delegation = true` | NS records in parent zone (same account, or cross-account via `parent_hosted_zone_role_arn`) |
| `create_acm_certificate = true` | ACM wildcard certificate for `*.<prefix>.<parent>` with DNS validation |
| `create_vpc = false` | Deploy into `existing_vpc_id` instead of creating a new VPC |
| `write_csk_prereqs_json = true` | Local `<prefix>-csk-prereqs.json` bundle for downstream installers |
| `write_cost_report = true` | Local `<prefix>-cost-report.txt` with estimated hourly/daily/weekly/monthly costs |
| `cost_use_dynamic_pricing = true` | Query AWS Price List API for rates in `var.aws_region` (requires aws CLI + jq) |

> **Bastion workstation:** When enabled, the bastion is an Ubuntu 24.04 LTS EC2 instance provisioned via cloud-init as a CSK/CCF installer jump host. It ships with **Docker, Podman, Ansible, OpenTofu, ORAS CLI, Flux CLI, kubectl, Helm, k9s, jq, yq, kind, clusterctl, Caddy, AWS CLI v2**, and related prerequisites — ready for use once Terraform completes the cloud-init readiness check. Access via SSH (optional) or **AWS Systems Manager Session Manager** (default profile attached).

---

## What This Module Provisions

| Component | File | Description |
|---|---|---|
| **Root composition** | `main.tf`, `moved.tf` | Stable input/output contract, module wiring, and state-safe upgrade mappings |
| **VPC & core networking** | `modules/network` | VPC, public/private subnets, route tables, IGW, NAT Gateways, intra-cluster SG |
| **S3 storage** | `modules/storage` | Bucket, versioning, SSE-S3, public access block, and lifecycle |
| **Bastion host** | `modules/bastion` | EC2 instance, TLS key generation, SSH/SSM access, operator IP lookup, cloud-init readiness probe |
| **EFS storage** | `modules/efs` | Encrypted file system, NFS security group, mount targets in every private subnet |
| **IAM user & policies** | `modules/identity` | Restricted IAM user, five policies, local credentials CSV |
| **Hosted CCF integration** | `hosted_ccf.tf`, `modules/hosted_ccf_registration/` | Default-off AWS credential handoff and pluggable external transport |
| **DNS and certificate** | `modules/dns` | Public/private zones, NS delegation, and optional wildcard ACM validation |
| **Prerequisites JSON** | `prereqs_json.tf` | Local `<prefix>-csk-prereqs.json` for downstream CSK/CCF installers |
| **Cost estimate report** | `cost_report.tf` | Local `<prefix>-cost-report.txt` with regional on-demand cost estimates |
| **Bastion bootstrap** | `files/bastion-csk-installer-prereqs.sh.tftpl` | Templated cloud-init script; tool versions pinned in `modules/bastion/main.tf` |
| **Operator IP lookup** | `files/lookup-operator-public-ip.sh` | Fallback public-IP discovery for bastion SSH/HTTPS security group rules |
| **Regional pricing lookup** | `files/lookup-region-pricing.sh` | AWS Price List API queries for the cost report |

---

## Repository Structure

```
terraform-cldr-csk-prereqs-deployer/
├── main.tf                          # Stable root composition and shared locals
├── moved.tf                         # State-safe root-to-module address migrations
├── modules/
│   ├── network/                     # VPC, subnets, routing, NAT, intra-cluster SG
│   ├── storage/                     # S3 bucket, versioning, SSE, lifecycle
│   ├── bastion/                     # EC2, key pair, SSH/SSM, operator IP lookup
│   ├── efs/                         # EFS file system, mount targets, NFS SG
│   ├── identity/                    # IAM user, policies, credentials CSV
│   └── dns/                         # Route 53 zones, delegation, ACM validation
├── prereqs_json.tf                  # Local CSK prerequisites JSON export
├── cost_report.tf                   # Local infrastructure cost estimate report
├── variables.tf                     # Input variable definitions
├── outputs.tf                       # Exported values for downstream installers
├── provider.tf                      # Terraform and provider version constraints
├── backend.tf.example               # Optional S3 remote state backend template
├── terraform.tfvars.sample          # Annotated example variable values
├── Makefile                         # init, fmt, validate, plan, apply, bastion helpers
├── .terraform.lock.hcl              # Pinned provider versions (committed for reproducibility)
├── .pre-commit-config.yaml          # fmt, validate, terraform-docs, shellcheck hooks
├── .terraform-docs.yml              # terraform-docs configuration
├── .github/workflows/terraform.yml  # CI: fmt, validate, shellcheck on push/PR
├── tests/module-architecture.sh     # Root contract and module-boundary safety check
└── files/
    ├── bastion-csk-installer-prereqs.sh.tftpl   # Bastion cloud-init bootstrap (templated)
    ├── lookup-operator-public-ip.sh             # Operator public IP lookup with fallbacks
    └── lookup-region-pricing.sh                 # Regional AWS Price List API lookup for cost report
└── scripts/                         # Optional manual DNS/Route53 helpers (not run by Terraform)
    ├── ccf-dns/
    │   ├── create-hosted-zones.sh
    │   ├── sync-awc-core.sh
    │   ├── sync-awc-data-services.sh
    │   ├── sync-public-records.sh
    │   ├── sync-private-records.sh
    │   ├── external-dns-values.example.yaml
    │   └── lib/caddy-reload.sh
```

Sensitive artifacts written locally (excluded by `.gitignore`):

- `<prefix>-bastion-ssh-key.pem` — auto-generated bastion private key
- `<prefix>-iam-credentials.csv` — IAM user access key and secret
- `<prefix>-csk-prereqs.json` — structured prerequisites bundle for downstream installers
- `<prefix>-cost-report.txt` — estimated infrastructure costs (hourly / daily / weekly / monthly)

---

## Architecture

The root module keeps the public contract and composes focused child modules. `moved.tf`
preserves all previous resource addresses during upgrades.

```mermaid
flowchart TB
    subgraph External["External connectivity"]
        Internet(["Internet"])
        VPN(["VPN / DirectConnect"])
    end

    subgraph TFModule["Terraform root module"]
        direction TB
        MAIN["main.tf<br/>stable root composition"]
        NETWORK["modules/network<br/>VPC · subnets · routing · intra-cluster SG"]
        S3_TF["modules/storage<br/>S3 bucket · versioning · lifecycle"]
        BASTION_TF["modules/bastion<br/>EC2 · key pair · SSH/SSM · operator IP"]
        EFS_TF["modules/efs<br/>EFS · NFS SG · mount targets"]
        IAM_TF["modules/identity<br/>IAM user · scoped policies · CSV export"]
        R53_TF["modules/dns<br/>zones · delegation · ACM validation"]
        JSON_TF["prereqs_json.tf<br/>local csk-prereqs.json export"]
        COST_TF["cost_report.tf<br/>local cost-report.txt · regional pricing"]
    end

    subgraph VPC["AWS VPC (new or existing_vpc_id)"]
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
            S3["S3 bucket {prefix}-{name}<br/>(create_s3_bucket = true)"]
            R53P["Public hosted zone<br/>{prefix}.{parent}"]
            R53V["Private hosted zone<br/>VPC-associated"]
        end
    end

    MAIN --> NETWORK --> VPC
    S3_TF -.-> S3
    BASTION_TF -.-> BASTION
    EFS_TF -.-> EFS
    IAM_TF -.-> S3
    IAM_TF -.-> R53P
    IAM_TF -.-> R53V
    R53_TF -.-> R53P
    R53_TF -.-> R53V
    R53_TF -.-> R53P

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

- **Private subnets** are always created and tagged `kubernetes.io/role/internal-elb=1` by default for internal load balancer placement. Set `enable_private_subnet_internal_elb_tag = false` to disable the tag.
- **NAT Gateways** are created only when `create_public_subnet = true`, one per public subnet. Private route tables receive a default route via NAT when NAT Gateways exist.
- **Bastion** is placed in the first public subnet, carries both the bastion SSH security group and the intra-cluster security group, and can reach private cluster nodes directly.
- **EFS mount targets** are created in every private subnet when `create_efs = true`.
- **IAM policies** scope EC2/ELB operations to the created VPC, IAM operations to `{prefix}-*` roles/policies, Route 53 to the created or referenced zones, and S3 to the created bucket; Glue catalog reads are not prefix-scoped.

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
- Bastion host (optional but typical) gives operators SSH and/or SSM access and a pre-built installer workstation.
- Restrict `bastion_ssh_allowed_cidrs` to trusted source addresses, or use `bastion_ssm_only = true` for SSM-only access with no SSH ingress.

---

## Existing VPC Mode

Use an existing VPC when CSK/CCF prerequisites should be added to shared or centrally managed network infrastructure instead of creating a dedicated VPC.

### End-to-end parity with new VPC

For the same downstream CSK/CCF workflow as a greenfield deploy, set `create_vpc = false`, provide `existing_vpc_id`, and keep all other flags the same (`create_public_subnet`, `create_bastion`, `create_efs`, etc.). Subnets, security groups, bastion, EFS, S3, IAM, Route 53, ACM, and JSON export behave identically — only the VPC resource is skipped in favour of a data lookup.

**Works end-to-end when:**

- The existing VPC has **free CIDR space** for new subnets (or you specify non-overlapping CIDRs)
- The VPC has **DNS support and DNS hostnames enabled** (required for private Route 53 zones)
- For public/bastion mode: the VPC does **not** already have an Internet Gateway attached (this module creates one when `create_public_subnet = true`)

**Does not reuse existing subnets** — the module always creates new subnets, route tables, and security groups inside the VPC you specify.

### Recommended configuration

```hcl
create_vpc        = false
existing_vpc_id   = "vpc-0fa61e54400f2c173"
aws_region        = "us-east-1"
prefix            = "phnxai"

# Required in practice: explicit CIDRs that fit inside the VPC and do not overlap existing subnets
private_subnets = [
  { name = "phnxai-csk-private-01", cidr = "10.0.101.0/24", az = "us-east-1a", tags = {} },
]

create_public_subnet = true   # set false if VPC already has an IGW and public connectivity
public_subnets = [
  { name = "phnxai-csk-public-01", cidr = "10.0.100.0/24", az = "us-east-1a", tags = {} },
]

create_bastion = true
create_efs     = true
# ... remaining flags unchanged from a new-VPC deployment
```

### Existing VPC checklist

| Step | Action |
|---|---|
| 1 | Confirm `existing_vpc_id` is in the same region as `aws_region` |
| 2 | Verify DNS support/hostnames are enabled on the VPC in AWS |
| 3 | Plan subnet CIDRs that fit inside the VPC CIDR and avoid overlap with existing subnets |
| 4 | If the VPC already has an IGW, set `create_public_subnet = false` (and `create_bastion = false` unless you add public subnets manually elsewhere) |
| 5 | Leave `vpc_cidr` unset or ignore it — the module reads CIDR from the existing VPC for outputs and EFS rules |
| 6 | Run `terraform plan` and confirm only new subnets/SG/resources are created, not a new VPC |

### Behaviour summary

| Topic | New VPC (`create_vpc = true`) | Existing VPC (`create_vpc = false`) |
|---|---|---|
| VPC resource | Created with `vpc_cidr` | Looked up via `data.aws_vpc`; not modified |
| `vpc_id` / `vpc_cidr` outputs | From created VPC | From existing VPC |
| Subnets, NAT, IGW, SG | Created | Created (same logic) |
| Auto subnet CIDR defaults | Derived from `vpc_cidr` variable | Derived from existing VPC CIDR — **may overlap** existing subnets |
| Internet Gateway | Created when `create_public_subnet = true` | Same — **fails** if VPC already has an IGW |
| Bastion, EFS, S3, IAM, DNS, JSON | Same | Same |
| Downstream installers | Same outputs / JSON file | Same outputs / JSON file |

### Common failure modes

| Symptom | Likely cause | Fix |
|---|---|---|
| `InvalidSubnet.Range` or CIDR overlap | Auto or manual subnet CIDR conflicts with existing subnets | Set explicit `private_subnets` / `public_subnets` in free space |
| `Network vpc-xxx already has an internet gateway` | `create_public_subnet = true` on a VPC with an IGW | Set `create_public_subnet = false` |
| Private Route 53 zone not resolving | VPC DNS support/hostnames disabled | Enable in AWS VPC settings before apply |
| `existing_vpc_id must be set when create_vpc is false` | Missing VPC ID | Set `existing_vpc_id = "vpc-..."` |

---

## Variable Dependencies and Conditional Logic

Rules enforced by **variable validation**, resource `count`/`for_each` logic, or optional data lookups. Invalid combinations fail at `terraform plan` with an explicit error.

### VPC

| When | Then | Enforced by |
|---|---|---|
| `create_vpc = false` | `existing_vpc_id` **required** | Variable validation |
| `create_vpc = true` | `existing_vpc_id` must be **empty** | Variable validation |
| `create_vpc = false` | `vpc_cidr` and `vpc_name` **ignored**; CIDR read from existing VPC | Logic |
| `create_vpc = false` | **Recommend** explicit `private_subnets` / `public_subnets` CIDRs | Operational (overlap risk) |

### Networking

| When | Then | Enforced by |
|---|---|---|
| `create_public_subnet = true` | Creates IGW, public subnets, EIPs, NAT Gateways, public route tables | Resource count |
| `create_public_subnet = false` | No IGW, NAT, or public subnets; private subnets only | Resource count |
| `create_public_subnet = false` | Private route tables have **no** default `0.0.0.0/0` route (VPN/DirectConnect routing assumed) | Logic |
| Private subnets | **Always created** (regardless of `create_vpc` or `create_public_subnet`) | Resource for_each |
| `enable_private_subnet_internal_elb_tag = true` | Adds `kubernetes.io/role/internal-elb=1` to every private subnet | Conditional tag merge |

### Bastion

| When | Then | Enforced by |
|---|---|---|
| `create_bastion = true` | `create_public_subnet = true` **required** | Variable validation |
| `bastion_ssm_only = true` | `bastion_enable_ssm = true` **required** | Variable validation |
| `bastion_ssm_only = true` | `create_bastion = true` **required** | Variable validation |
| `bastion_ssm_only = true` | No SSH key pair, no SSH/HTTPS SG ingress rules | Logic |
| `bastion_enable_ssm = true` | SSM instance profile attached; `bastion_ssm_connect_command` output populated | Logic |
| `bastion_include_current_ip = true` + non-empty `bastion_ssh_allowed_cidrs` + not `bastion_ssm_only` | Operator public IP added to bastion SG (live lookup or `bastion_operator_public_ip`) | Logic |
| `bastion_operator_public_ip` set | Skips live IP lookup script | Logic |
| `bastion_ssh_allowed_cidrs = []` | SSH and HTTPS open to `0.0.0.0/0` (when not `bastion_ssm_only`) | Logic |

### S3

| When | Then | Enforced by |
|---|---|---|
| `create_s3_bucket = true` | `s3_bucket_name` **must be non-empty** | Variable validation |
| `create_s3_bucket = true` + `s3_bucket_name != ""` | Bucket created as `<prefix>-<s3_bucket_name>` | Resource count |
| `s3_bucket_advanced_features = true` | `create_s3_bucket = true` and `s3_bucket_name` **required** | Variable validation |

### IAM

| When | Then | Enforced by |
|---|---|---|
| `create_iam_user = true` | IAM user + local `<prefix>-iam-credentials.csv` created | Resource count |
| `create_iam_policies = true` | `create_iam_user = true` **required** | Variable validation |
| `create_iam_policies = true` | Five policies created | Resource count |
| `create_iam_user = true` + `create_iam_policies = true` | Policies **attached** to user | Resource count |
| `create_public_hosted_zone = false` | Route 53 IAM policy uses `existing_public_hosted_zone_id` | Logic |
| `create_private_hosted_zone = false` | Route 53 IAM policy uses `existing_private_hosted_zone_id` | Logic |

### Hosted CCF cloud credential registration

| When | Then | Enforced by |
|---|---|---|
| `enable_hosted_ccf_registration = false` | No registration contract or transport resources | Module resource count |
| `enable_hosted_ccf_registration = true` | HTTPS CCF URL, domain/org, robot keys, credential name, AWS account/region, and AWS key pair required | Module preconditions |
| `hosted_ccf_transport_mode = "manual"` | Validates handoff only; no network request | Module resource count |
| `hosted_ccf_transport_mode = "external"` | Absolute operator-supplied executable required | Module preconditions |

Hosted CCF is an alternative to, and does not alter, the normal CSK → self-managed CCF → AWC flow. No authoritative public hosted CCF endpoint, robot authentication scheme, or provider payload schema is available, so this implementation deliberately supplies no guessed defaults.

### Route 53 and ACM

| When | Then | Enforced by |
|---|---|---|
| `create_public_hosted_zone = true` | Child public zone `<prefix>.<parent>` created; `existing_public_hosted_zone_id` ignored | Logic |
| `create_private_hosted_zone = true` | Private zone associated with VPC; `existing_private_hosted_zone_id` ignored | Logic |
| `create_parent_ns_delegation = true` | `create_public_hosted_zone = true` **required** | Variable validation |
| `create_parent_ns_delegation = true` | NS records created in parent zone (same account or via `parent_hosted_zone_role_arn`) | Resource count |
| `parent_hosted_zone_role_arn` set | `create_public_hosted_zone = true` and `create_parent_ns_delegation = true` **required** | Variable validation |
| `create_parent_ns_delegation = false` | Child zone created; use `route53_public_zone_name_servers` for manual delegation | Logic |
| `parent_hosted_zone_role_arn` set + `create_parent_ns_delegation = true` | Assumes role in parent account for zone lookup and NS records | Provider alias |
| `create_acm_certificate = true` | `create_public_hosted_zone = true` **required** | Variable validation |

### EFS, JSON export, and cost report

| When | Then | Enforced by |
|---|---|---|
| `create_efs = true` | EFS + mount targets in **every** private subnet created by this module | Resource for_each |
| `write_csk_prereqs_json = true` | Writes `<prefix>-csk-prereqs.json` locally; `csk_prereqs_json_file` output set | Resource count |
| `write_csk_prereqs_json = false` | No JSON file; `csk_prereqs_json_file` output empty | Logic |
| `write_cost_report = true` | Writes `<prefix>-cost-report.txt` locally; `cost_report_file` output set | Resource count |
| `cost_use_dynamic_pricing = true` | Calls `files/lookup-region-pricing.sh` for `var.aws_region` at plan/apply | External data source |
| `cost_use_dynamic_pricing = true` | **Requires** AWS CLI + jq; uses `pricing:GetProducts` | Operational |
| `cost_use_dynamic_pricing = false` | Legacy unverified static us-east-1 constants (no Pricing API call) | Logic |

### Output availability

| Output | Populated when |
|---|---|
| `vpc_id`, `vpc_cidr`, `private_subnets` | Always |
| `public_subnets` | Public subnets exist (`create_public_subnet = true`) |
| `bastion_*` outputs | `create_bastion = true` (SSH outputs empty when `bastion_ssm_only = true`) |
| `bastion_ssm_connect_command` | `create_bastion = true` and `bastion_enable_ssm = true` |
| `efs_id` | `create_efs = true` |
| `s3_bucket_*` | `create_s3_bucket = true` and `s3_bucket_name != ""` |
| `iam_user_name` | `create_iam_user = true` |
| `iam_policy_names` | `create_iam_policies = true` |
| `hosted_ccf_handoff` | `enable_hosted_ccf_registration = true`; contains non-secret handoff metadata only |
| `route53_*` | Respective `create_*_hosted_zone = true` |
| `acm_certificate_arn` | `create_acm_certificate = true` and `create_public_hosted_zone = true` |
| `csk_prereqs_json_file` | `write_csk_prereqs_json = true` |
| `cost_report_file` | `write_cost_report = true` |

> The structured `csk_prereqs` object is written to the local JSON file only — it is **not** exported as a Terraform output (to keep apply logs readable).

### Quick dependency reference

```
create_vpc=false          → existing_vpc_id required
create_bastion=true       → create_public_subnet=true
bastion_ssm_only=true     → bastion_enable_ssm=true
create_acm_certificate=true → create_public_hosted_zone=true
create_s3_bucket=true     → s3_bucket_name must be non-empty for bucket to exist
s3_bucket_advanced_features=true → create_s3_bucket=true + s3_bucket_name set
create_iam_policies=true  → create_iam_user=true (required)
enable_hosted_ccf_registration=true → complete hosted CCF + AWS credential inputs required
hosted_ccf_transport_mode=external → absolute approved transport executable required
create_parent_ns_delegation=true → create_public_hosted_zone=true (required)
parent_hosted_zone_role_arn set → create_public_hosted_zone=true + create_parent_ns_delegation=true
write_cost_report=true      → cost_report_file output + local txt file
cost_use_dynamic_pricing=true → aws CLI + jq required at plan/apply
```

---

## Prerequisites

| Requirement | Details |
|---|---|
| **IaC runtime** | Terraform `>= 1.3` or OpenTofu `>= 1.6` |
| **AWS credentials** | Environment variables, IAM role, or SSO profile with permissions to create VPC, EC2, EFS, S3, IAM, and Route 53 resources |
| **AWS CLI + jq / curl** | AWS CLI + jq for dynamic cost reporting; curl for operator public IP lookup when SSH mode, current-IP inclusion, and a non-empty allowlist are enabled without an explicit operator IP |
| **Pricing API access** | `pricing:GetProducts` (often included in read-only AWS access) when dynamic cost reporting is enabled |
| **Parent hosted zone** | Required only when `create_public_hosted_zone = true` and `create_parent_ns_delegation = true`. Same-account delegation uses credentials in the deployment account. For a parent zone in another account, set `create_parent_ns_delegation = false` and delegate manually using `route53_public_zone_name_servers`, **or** set `parent_hosted_zone_role_arn` to assume a role in the parent account for automatic NS record creation |
| **Downstream installers** | `csk-cluster-manager` and/or `ccf-install` for the next deployment phase |

---

## Pre-run Configuration Checklist

Use this checklist before the [README run sequences](../README.md#quick-start), whether using Make, direct Terraform, or the legacy single-file workflow. Only `prefix` and `aws_region` have no Terraform defaults; other values below become required by the selected workflow or must be reviewed for your environment. `terraform.tfvars.sample` is a **source template**, not a deployment-ready environment: it enables public networking, bastion, EFS, S3, IAM, and DNS even though several module defaults are off.

### Files to edit and files not to edit

This repository does **not** load an `.env` file. Terraform reads HCL inputs from tfvars; AWS authentication comes from the standard AWS credential chain, separately.

| Workflow | Editable source and command | Before continuing |
|---|---|---|
| Standalone Make (recommended) | `make init-config PREFIX=coetest`, then `vi terraform.tfvars.coetest` | Initializer copies the sample, sets `prefix`, and initializes/selects workspace `coetest`. Existing files are not overwritten. Configure any backend first. |
| Standalone direct Terraform | `cp terraform.tfvars.sample terraform.tfvars.coetest`, then `vi terraform.tfvars.coetest` | Set `prefix = "coetest"` yourself. Use workspace `coetest` and explicitly pass `-var-file=terraform.tfvars.coetest` to plan/apply; this filename is **not** auto-loaded by Terraform. |
| Legacy single deployment | `cp terraform.tfvars.sample terraform.tfvars`, then `vi terraform.tfvars` | Terraform auto-loads this filename. Use raw Terraform in `default`, not the prefix-inferencing Make wrappers. |
| E2E-managed deployment | Edit the authoritative configuration in the automation repository, not its generated/copied files here | This repository's helpers refer to `config/terraform.tfvars.<prefix>` and `config/generated.terraform-tags.auto.tfvars` upstream. Follow that repository's `sync-config`/prereqs workflow; a standalone wrapper here only passes its local tfvars, not an upstream auto-tfvars file. |
| Optional S3 state backend | `cp backend.tf.example backend.tf`, then `vi backend.tf` | See backend checklist below; do this before the first init, including `make init-config`. |

`coetest` is an example, not a required name. Replace it consistently in the filename, `prefix`, workspace, and `PREFIX` argument. Before copying a template, check that the destination does not already exist; reopen existing configuration instead of overwriting it. In `vi`: `i` enters insert mode; `Esc`, `:wq`, `Enter` saves and quits; `Esc`, `:q!`, `Enter` discards unsaved edits.

**Do not edit generated files:** `.terraform/`, `terraform.tfstate*`, `terraform.tfstate.d/`, `<prefix>-bastion-ssh-key.pem`, `<prefix>-iam-credentials.csv`, `<prefix>-csk-prereqs.json`, `<prefix>-cost-report.txt`, or E2E `generated.*` files. Change the owning source and regenerate through its workflow. Generated Caddy snippets from the optional DNS helpers likewise come from script configuration, not hand edits to generated output. `variables.tf`, `provider.tf`, and the bootstrap template define module behavior; operator values belong in tfvars, not those files.

### AWS identity and credential checklist

- [ ] Choose the intended AWS account/role and ensure permissions for the **enabled** resources (VPC/EC2, EFS, S3, IAM, Route 53, and ACM as applicable). The created restricted IAM user is an output for downstream installers, not the credential used to create itself.
- [ ] Prefer an IAM role or a named SSO profile. For a locally configured SSO profile, use `export AWS_PROFILE=your-sso-profile`, then `aws sso login --profile "$AWS_PROFILE"`. Replace the profile name; it is not supplied by this repository.
- [ ] If your approved credential mechanism uses environment variables, verify `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, and (for temporary credentials) `AWS_SESSION_TOKEN` are set through that mechanism. Remove stale environment credentials when switching to a profile; they can override profile credentials. Never place keys in tfvars, scripts, backend configuration, documentation, or shell command history.
- [ ] Set `aws_region` in tfvars. If using `AWS_REGION` / `AWS_DEFAULT_REGION` for CLI helpers, keep them aligned; they do not replace the provider's explicit `aws_region = ...` input.
- [ ] Run `aws sts get-caller-identity` locally to confirm account/role before plan. This is read-only but returns account identifiers; do not paste credential files or identity output into public reports.
- [ ] Protect state, saved plans, PEM/CSV exports, and the prerequisites bundle. Check `git status --short` and `git check-ignore terraform.tfvars.coetest` before staging anything: the current `.gitignore` covers `*.tfvars`, but **not** `terraform.tfvars.<prefix>`. Keep per-prefix inputs and local `backend.tf` untracked (for example via a local Git exclude); gitignore is not a secrets vault.

### Terraform input checklist

Review these exact names in `vi terraform.tfvars.coetest` (or `vi terraform.tfvars` for legacy). Commented inputs can be left absent when their defaults fit; do not copy illustrative IPs, IDs, domains, or team names blindly.

| Check | Names to verify/update | Requirement and expected decision |
|---|---|---|
| Required identity | `prefix`, `aws_region` | Unique 4–10 character prefix, matching workspace and downstream CSK/CCF/AWC resources; correct AWS region. Prefer lowercase letters/digits/hyphens for resource naming. Replace sample `phnxai`. |
| Ownership | `owner`, `tags` (`Owner` key) | Operational review, not a Terraform-required input. Replace sample team with your owner; `tags.Owner` overrides `owner`. |
| New/existing VPC | `create_vpc`, `existing_vpc_id`, `vpc_cidr` | New: leave `existing_vpc_id = ""` and choose non-overlapping `vpc_cidr`. Existing: set `create_vpc = false` and a real VPC ID in `aws_region`; `vpc_cidr` is ignored. Verify VPC DNS support/hostnames. |
| Subnet topology | `private_subnets`, `public_subnets` | Each entry needs `name`, `cidr`, `az`, `tags`. Empty lists derive one subnet each in the first available AZ, **not** one per AZ. Explicitly choose free CIDRs and region-correct AZs, especially in an existing VPC; use multiple AZs if required. |
| Connectivity | `create_public_subnet`, `create_bastion` | Public/NAT model: public tier on; bastion optional but requires public tier. VPN/DirectConnect model: both off, with routing/egress provided externally. Existing VPC with an IGW: public tier must be off with this module; it cannot reuse that IGW or place a bastion in pre-existing subnets. |
| Subnet tags | `enable_private_subnet_internal_elb_tag`, `enable_public_subnet_elb_tag` | Private internal-ELB tag defaults true. Public ELB tag defaults false for cluster-manager; legacy/tp CSK may need true. E2E may supply the latter via generated auto-tfvars: change its source, not generated output. |
| Optional naming | `vpc_name`, `private_subnet_name`, `public_subnet_name`, `private_route_table_name`, `public_route_table_name`, `nat_gateway_name`, `security_group_intra_name` | Leave empty for prefix-derived names, or review deliberate overrides. |
| Bastion access | `bastion_enable_ssm`, `bastion_ssm_only`, `bastion_ssh_private_key_file`, `bastion_use_eip` | For SSM-only, require `create_bastion = true` and `bastion_enable_ssm = true`; no SSH key/SSH ingress is created. Otherwise `null` key path auto-generates a PEM in this module directory; a supplied path must point to your existing private key. The default EIP provides a stable public address; set `bastion_use_eip = false` to use the instance's auto-assigned address. Enabling EIP on an existing bastion changes its public IP and requires updating DNS/clients. Removing an existing EIP may leave the bastion without a public IP; plan connectivity recovery before applying. |
| Bastion exposure | `bastion_ssh_allowed_cidrs`, `bastion_include_current_ip`, `bastion_operator_public_ip` | For SSH mode replace **all** sample allowlist IPs with trusted CIDRs. Empty allowlist opens SSH/HTTPS to `0.0.0.0/0` even when auto-IP is true. Auto-IP only appends when allowlist is non-empty; explicit operator IPv4 bypasses lookup, but still requires `bastion_include_current_ip = true`. SSM-only does not create these SSH/HTTPS rules. |
| Bastion sizing/image/metadata | `bastion_instance_type`, `bastion_image_name`, `bastion_image_owner`, `bastion_require_imdsv2`, `bastion_imds_hop_limit` | Optional when bastion enabled. Review image/instance compatibility (default Ubuntu 24.04 amd64), capacity/cost, and metadata policy; hop limit 1–64, usually 1 or 2 for containers needing role access. |
| S3 | `create_s3_bucket`, `s3_bucket_name`, `s3_bucket_advanced_features` | When creating, non-empty suffix required; final name is lowercase `<prefix>-<s3_bucket_name>` and must be globally available. Advanced features require bucket creation and suffix. |
| IAM | `create_iam_user`, `create_iam_policies`, `iam_additional_name_patterns` | Policies require user creation. Extra wildcard patterns broaden permissions: leave empty unless explicitly needed. |
| EFS | `create_efs` | Optional; mount targets are created in this module's private subnets. |
| DNS names/zones | `parent_hosted_zone`, `create_public_hosted_zone`, `create_private_hosted_zone` | Choose a domain you control instead of sample `clouderapartners.click`. Both zone names use `<prefix>.<parent_hosted_zone>`. Defaults create both zones, so explicitly disable unneeded zones. |
| Parent delegation | `create_parent_ns_delegation`, `parent_hosted_zone_role_arn` | Delegation requires public zone creation. Same account: role empty. Cross-account automatic: real assumable parent-account role plus both flags true. Manual delegation: delegation false, role empty, and arrange parent NS updates separately. With public zone off, delegation must also be off. |
| Existing DNS policy scope | `existing_public_hosted_zone_id`, `existing_private_hosted_zone_id` | When the corresponding zone is not created and IAM policies must access it, replace `ZREPLACEPUBLICHOSTEDZONEIDHERE` / `ZREPLACEPRIVATEHOSTEDZONEIDHERE` with actual zone IDs. These inputs scope IAM; they do not import/manage existing zones. |
| ACM | `create_acm_certificate` | Optional; requires public zone creation. DNS validation also needs the child zone to be publicly delegated/resolvable, including manual delegation where selected. |
| Local exports | `write_csk_prereqs_json`, `write_cost_report` | Default true. Decide whether installer bundle and estimate are needed; regenerate rather than editing exports. |
| Pricing | `cost_use_dynamic_pricing`, `cost_assumed_nat_data_gb_month`, `cost_assumed_efs_storage_gb`, `cost_assumed_s3_storage_gb`, `cost_bastion_hourly_usd` | Legacy dynamic pricing retains default true and needs AWS CLI, jq, and `pricing:GetProducts` during plan. Set false to avoid live lookup. Fallback compatibility is retained with explicit warnings; static estimates are unverified, not quotes. `cost_pricing_region` is accepted but ignored. Use [offline v1 reports](cost-report.md) for traceable evidence. |
| Destruction safety | `prereqs_force_destroy` | Keep false unless intentionally allowing deletion of non-empty child DNS zones/S3 buckets in a lab teardown. Not required for deployment. |

### Optional backend checklist

In `vi backend.tf`, replace `bucket = "REPLACE-ME-terraform-state-bucket"` with an **existing**, access-controlled state bucket; review `key`, `region`, `encrypt = true`, and `use_lockfile = true`. Backend `region` is the bucket's region, not necessarily the deployment region. Do not put AWS secrets in this file; backend authentication also uses the AWS credential chain. The template's native S3 locking needs **Terraform >= 1.10**; the module minimum and CI's Terraform 1.9.8 are insufficient for that template. Do not assume OpenTofu 1.6 supports it.

For a fresh environment, configure before `terraform init`. For an existing state, back it up securely and deliberately run `terraform init -migrate-state` after editing; review migration prompts. Do not use migration as a validation command. Without a backend block, state is local (named workspaces use `terraform.tfstate.d/<prefix>/`); remote workspace state layout is backend-specific.

### Validation and execution order

1. Edit sources and complete the identity/input/backend checks above. Ensure the intended workspace and prefix match; avoid leaving an unrelated `terraform.tfvars` or `*.auto.tfvars` beside per-prefix inputs, because Terraform auto-loads those too.
2. For configuration-only checks without backend initialization, use the existing CI sequence: `terraform fmt -check -recursive`, `terraform init -backend=false`, `terraform validate`. Init downloads providers/modules and updates local initialization data; it does not provision AWS resources. Validate checks configuration, **not** your selected tfvars, identity, CIDR availability, or permissions. Use a separate clean checkout for backend-disabled checks on an already initialized deployment.
3. Follow the [README workflow](../README.md#quick-start): normal `terraform init`, then create/select the intended workspace (Make handles this). Make users can run `make show-config PREFIX=coetest`, `make fmt-check`, and `make validate PREFIX=coetest`. **`make validate` runs normal init**, not CI's backend-disabled init.
4. Review `make show-config` output as a convenience check, not exhaustive validation: it initializes/selects a workspace, uses simple text matching, and may flag owner/domain/CIDR fields even when a feature is disabled. It does not reliably detect copied sample IPs or every placeholder/flag mismatch; use the conditional checklist above. For valid configurations it rejects, use direct Terraform after manual review rather than inventing values to satisfy the helper.
5. Run `make plan PREFIX=coetest` or `terraform plan -var-file=terraform.tfvars.coetest` and inspect it. Plan is **not offline**: it reads AWS and may call operator-IP/pricing services, but does not apply infrastructure changes. Reconfirm account, region, workspace, CIDRs, ingress, DNS ownership, enabled resources, and unexpected replacements/deletions.
6. Only after review, run the matching apply command. Keep `TF_AUTO_APPROVE` unset or `no` for interactive review. Retrieve outputs from the same workspace; securely hand generated artifacts to downstream installers. Do not print the credentials CSV, private key, or full state/JSON outputs into shared logs.

No dedicated Markdown test suite is configured here. The CI checks above validate Terraform/shell sources; `make docs` generates `docs/terraform-docs.md`, not this handwritten checklist.

## Quick Start

Use the maintained [README Quick Start](../README.md#quick-start) for the Make, direct per-prefix, and legacy command sequences, after completing the [pre-run checklist](#pre-run-configuration-checklist).

### Collect outputs for downstream installers

```bash
terraform output vpc_id
terraform output private_subnets
terraform output bastion_ip                         # when create_bastion = true
terraform output bastion_ssh_login_command          # ready-to-run SSH command
terraform output bastion_ssm_connect_command        # when bastion_enable_ssm = true
terraform output csk_prereqs_json_file              # path to local JSON bundle (default on)
terraform output cost_report_file                   # path to local cost estimate (default on)
terraform output efs_id                             # when create_efs = true
terraform output s3_bucket_name                     # when create_s3_bucket = true
terraform output acm_certificate_arn                # when create_acm_certificate = true
terraform output route53_public_zone                # when create_public_hosted_zone = true
terraform output route53_private_zone               # when create_private_hosted_zone = true
```

When `write_csk_prereqs_json = true` (default), a local `<prefix>-csk-prereqs.json` file is also written — see [CSK Prerequisites JSON](#csk-prerequisites-json).

When `write_cost_report = true` (default), a local `<prefix>-cost-report.txt` file is also written — see [Cost Estimate Report](#cost-estimate-report).

Pass individual outputs or the JSON file into `csk-cluster-manager` and `ccf-install` as required by those tools.

---

## Input Variables

See [Variable Dependencies and Conditional Logic](#variable-dependencies-and-conditional-logic) for required combinations (e.g. `create_bastion = true` requires `create_public_subnet = true`).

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
| `create_vpc` | `bool` | `true` | Create a new VPC; set `false` to deploy into `existing_vpc_id` |
| `existing_vpc_id` | `string` | `""` | **Required when `create_vpc = false`**. Must be empty when `create_vpc = true` |
| `vpc_cidr` | `string` | `10.0.0.0/16` | CIDR for a new VPC only; ignored when `create_vpc = false` |
| `vpc_name` | `string` | `<prefix>-csk-vpc` | VPC name when `create_vpc = true` only |

### Private networking

| Variable | Type | Default | Description |
|---|---|---|---|
| `private_subnets` | `list(object)` | Single `/24` in first AZ | Private subnet definitions (`name`, `cidr`, `az`, `tags`) |
| `enable_private_subnet_internal_elb_tag` | `bool` | `true` | Add `kubernetes.io/role/internal-elb=1` to private subnets |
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
| `create_bastion` | `bool` | `false` | Launch bastion in first public subnet. **Requires `create_public_subnet = true`** |
| `bastion_instance_type` | `string` | `t3.medium` | EC2 instance type |
| `bastion_use_eip` | `bool` | `true` | Allocate and associate a dedicated Elastic IP; false uses the instance's automatically assigned public address |
| `bastion_image_name` | `string` | Ubuntu 24.04 Noble AMI pattern | AMI name filter (wildcards supported) |
| `bastion_image_owner` | `string` | `099720109477` | AMI owner account (Canonical) |
| `bastion_ssh_private_key_file` | `string` | `null` | Path to existing private key; `null` auto-generates RSA 4096-bit key |
| `bastion_ssh_allowed_cidrs` | `list(string)` | `[]` | Source CIDRs for ports 22 and 443; empty list opens both to `0.0.0.0/0` |
| `bastion_include_current_ip` | `bool` | `true` | Auto-add the public IP of the machine running Terraform to SSH/HTTPS allowed CIDRs |
| `bastion_operator_public_ip` | `string` | `""` | Set manually to skip live IP lookup when corporate network blocks lookup endpoints |
| `bastion_enable_ssm` | `bool` | `true` | Attach SSM instance profile for Session Manager access |
| `bastion_ssm_only` | `bool` | `false` | SSM-only access; **requires `bastion_enable_ssm = true`**. Skips SSH key and ingress rules |
| `bastion_require_imdsv2` | `bool` | `false` | Require IMDSv2 on the bastion instance metadata service |
| `bastion_imds_hop_limit` | `number` | `1` | Metadata hop limit when IMDSv2 is enabled; use `2` if containers need instance-role credentials |
| `bastion_install_ccf_dns_scripts` | `bool` | `true` | Include the CCF DNS runtime toolkit in bastion user data |
| `bastion_ccf_dns_install_user` | `string` | `auto` | Toolkit destination account: `auto`, `root`, `ec2-user`, or `ubuntu` |

### Local export files

| Variable | Type | Default | Description |
|---|---|---|---|
| `write_csk_prereqs_json` | `bool` | `true` | Write local `<prefix>-csk-prereqs.json` with VPC, subnets, bastion, DNS, S3, and IAM values |
| `write_cost_report` | `bool` | `true` | Write local `<prefix>-cost-report.txt` with estimated infrastructure costs |
| `cost_use_dynamic_pricing` | `bool` | `true` | Legacy AWS Price List API; missing-price fallback warns; set false to avoid live lookup |
| `cost_assumed_nat_data_gb_month` | `number` | `100` | Assumed NAT data processing GB/month per gateway (cost report) |
| `cost_assumed_efs_storage_gb` | `number` | `50` | Assumed EFS Standard storage GB (cost report) |
| `cost_assumed_s3_storage_gb` | `number` | `100` | Assumed S3 Standard storage GB (cost report) |
| `cost_bastion_hourly_usd` | `number` | `0.0416` | Fallback bastion $/hour when dynamic pricing is off or API lookup fails |
| `cost_pricing_region` | `string` | `us-east-1` | Deprecated, accepted but ignored; static constants are unverified us-east-1 |

### S3 bucket *(optional)*

| Variable | Type | Default | Description |
|---|---|---|---|
| `create_s3_bucket` | `bool` | `false` | Create an S3 bucket for cluster/CCF backups |
| `s3_bucket_name` | `string` | `""` | Bucket suffix; **must be non-empty** for bucket creation. Final name: `<prefix>-<name>` |
| `s3_bucket_advanced_features` | `bool` | `false` | Hardening features; only applies when `create_s3_bucket = true` and `s3_bucket_name` is set |

### IAM *(optional)*

| Variable | Type | Default | Description |
|---|---|---|---|
| `create_iam_user` | `bool` | `false` | Create IAM user `<prefix>-csk-ccf-awc-restricted` and export credentials CSV |
| `create_iam_policies` | `bool` | `false` | Create and attach five IAM policies to the user |
| `iam_additional_name_patterns` | `list(string)` | `[]` | Extra wildcard name patterns beyond the default `<prefix>-*` |

### Hosted CCF cloud credential registration *(optional)*

| Variable | Type | Default | Description |
|---|---|---|---|
| `enable_hosted_ccf_registration` | `bool` | `false` | Enable the isolated hosted CCF integration |
| `hosted_ccf_url` | `string` | `""` | Hosted CCF HTTPS base URL |
| `hosted_ccf_domain` | `string` | `""` | Hosted CCF domain or organization |
| `hosted_ccf_robot_access_key` | sensitive `string` | `""` | Robot user access key |
| `hosted_ccf_robot_secret_key` | sensitive `string` | `""` | Robot user secret key |
| `hosted_ccf_credential_name` | `string` | `""` | AWS cloud credential name |
| `hosted_ccf_aws_account_id` | `string` | `""` | Twelve-digit AWS account ID |
| `hosted_ccf_aws_region` | `string` | `""` | AWS region; empty uses `aws_region` |
| `hosted_ccf_aws_access_key_id` | sensitive `string` | `""` | AWS access key ID; required when enabled |
| `hosted_ccf_aws_secret_access_key` | sensitive `string` | `""` | AWS secret access key; required when enabled |
| `hosted_ccf_transport_mode` | `string` | `manual` | `manual` handoff or approved `external` transport |
| `hosted_ccf_transport_command` | `string` | `""` | Absolute executable path for external mode |

Sensitive variables are redacted from normal Terraform output and never written to outputs, prereqs JSON, generated files, or command arguments by this module. Terraform `sensitive` is not ephemeral: values may remain in state. Use encrypted access-controlled remote state, inject values through `TF_VAR_*` or an approved secret manager, and rotate them after registration.

### EFS *(optional)*

| Variable | Type | Default | Description |
|---|---|---|---|
| `create_efs` | `bool` | `false` | Create encrypted EFS with mount targets in all private subnets |

### Route 53 hosted zones *(optional)*

| Variable | Type | Default | Description |
|---|---|---|---|
| `parent_hosted_zone` | `string` | `clouderapartners.click` | Parent domain used to form `<prefix>.<parent_hosted_zone>` |
| `create_public_hosted_zone` | `bool` | `true` | Create `<prefix>.<parent>` public zone |
| `create_parent_ns_delegation` | `bool` | `true` | Auto-create NS records; **requires `create_public_hosted_zone = true`** |
| `parent_hosted_zone_role_arn` | `string` | `""` | Cross-account role for NS delegation when parent zone is in another account |
| `create_acm_certificate` | `bool` | `false` | Wildcard ACM cert; **requires `create_public_hosted_zone = true`** |
| `create_private_hosted_zone` | `bool` | `true` | Create `<prefix>.<parent>` private zone associated with the VPC |
| `existing_public_hosted_zone_id` | `string` | placeholder | Used in Route 53 IAM policy when `create_public_hosted_zone = false` |
| `existing_private_hosted_zone_id` | `string` | placeholder | Used in Route 53 IAM policy when `create_private_hosted_zone = false` |

---

## Outputs

All outputs are always defined. When a feature is disabled, string outputs are `""`, lists/maps are empty, and Route 53 zone outputs are `null`.

| Output | Populated when | Description |
|---|---|---|
| `vpc_id` | always | VPC ID (created or existing) |
| `vpc_cidr` | always | VPC CIDR block |
| `private_subnets` | always | List of `{ id, name }` for private subnets |
| `public_subnets` | `create_public_subnet = true` | List of `{ id, name }` for public subnets; empty when no public tier |
| `bastion_ip` | `create_bastion = true` | Bastion public IP (or private IP if no public IP) |
| `bastion_instance_id` | `create_bastion = true` | Bastion EC2 instance ID |
| `bastion_eip_allocation_id` | `create_bastion = true` and `bastion_use_eip = true` | Bastion Elastic IP allocation ID; empty when disabled |
| `bastion_keypair_name` | `create_bastion = true` and not `bastion_ssm_only` | EC2 key pair name |
| `bastion_ssh_key_file` | `create_bastion = true`, not `bastion_ssm_only`, auto-generated key | Path to the SSH private key PEM file |
| `bastion_ssh_login_command` | `create_bastion = true` and not `bastion_ssm_only` | Ready-to-run SSH command |
| `bastion_ssm_connect_command` | `create_bastion = true` and `bastion_enable_ssm = true` | Ready-to-run SSM Session Manager command |
| `bastion_allowed_cidrs` | `create_bastion = true` and not `bastion_ssm_only` | Effective SSH/HTTPS allowed CIDRs (includes operator IP when enabled) |
| `efs_id` | `create_efs = true` | EFS file system ID |
| `s3_bucket_name` | `create_s3_bucket = true` and `s3_bucket_name` set | S3 bucket name (`<prefix>-<name>`) |
| `s3_bucket_arn` | `create_s3_bucket = true` and `s3_bucket_name` set | S3 bucket ARN |
| `iam_user_name` | `create_iam_user = true` | Restricted IAM user name (`<prefix>-csk-ccf-awc-restricted`) |
| `iam_policy_names` | `create_iam_policies = true` | Map of EC2, Glue, IAM, Route 53, and S3 policy names |
| `route53_public_zone` | `create_public_hosted_zone = true` | `{ id, name }` for the public zone; `null` when disabled |
| `route53_public_zone_name_servers` | `create_public_hosted_zone = true` | Name servers for manual NS delegation; empty list when disabled |
| `route53_private_zone` | `create_private_hosted_zone = true` | `{ id, name }` for the private zone; `null` when disabled |
| `acm_certificate_arn` | `create_acm_certificate = true` and `create_public_hosted_zone = true` | ACM certificate ARN; `""` when disabled |
| `csk_prereqs_json_file` | `write_csk_prereqs_json = true` | Local path to `<prefix>-csk-prereqs.json` |
| `cost_report_file` | `write_cost_report = true` | Local path to `<prefix>-cost-report.txt` |

> The structured `csk_prereqs` object is **not** printed in apply output (to keep logs readable). Use `<prefix>-csk-prereqs.json` or the individual outputs above.

### Example output

Typical full deployment (`prefix = "coepse"`, `aws_region = "us-west-1"`). Infrastructure IDs and IPs below are illustrative placeholders:

```bash
Outputs:

acm_certificate_arn = ""
bastion_allowed_cidrs = tolist([
  "203.0.113.10/32",
  "203.0.113.11/32",
  "198.51.100.20/32",
])
bastion_instance_id = "i-0123456789abcdef0"
bastion_ip = "203.0.113.50"
bastion_keypair_name = "coepse-csk-bastion-keypair"
bastion_ssh_key_file = "./coepse-bastion-ssh-key.pem"
bastion_ssh_login_command = "ssh -i ./coepse-bastion-ssh-key.pem ubuntu@203.0.113.50"
bastion_ssm_connect_command = "aws ssm start-session --target i-0123456789abcdef0 --region us-west-1"
cost_report_file = "./coepse-cost-report.txt"
csk_prereqs_json_file = "./coepse-csk-prereqs.json"
efs_id = "fs-0abc1234567890def"
iam_policy_names = tomap({
  "ccf_restricted_ec2" = "coepse-restricted-ec2-policy"
  "ccf_restricted_glue" = "coepse-restricted-glue-policy"
  "ccf_restricted_iam" = "coepse-restricted-iam-policy"
  "ccf_restricted_route53" = "coepse-restricted-route53-policy"
  "ccf_restricted_s3" = "coepse-restricted-s3-policy"
})
iam_user_name = "coepse-csk-ccf-awc-restricted"
private_subnets = [
  {
    "id" = "subnet-0abc1234567890def"
    "name" = "coepse-csk-private-01"
  },
]
public_subnets = [
  {
    "id" = "subnet-0def9876543210abc"
    "name" = "coepse-csk-public-01"
  },
]
route53_private_zone = {
  "id" = "Z0EXAMPLEPRIVATE1"
  "name" = "coepse.clouderapartners.click"
}
route53_public_zone = {
  "id" = "Z0EXAMPLEPUBLIC01"
  "name" = "coepse.clouderapartners.click"
}
route53_public_zone_name_servers = tolist([
  "ns-1234.awsdns-12.org",
  "ns-567.awsdns-34.co.uk",
  "ns-890.awsdns-56.com",
  "ns-123.awsdns-78.net",
])
s3_bucket_arn = "arn:aws:s3:::coepse-ccf-artifacts"
s3_bucket_name = "coepse-ccf-artifacts"
vpc_cidr = "10.0.0.0/16"
vpc_id = "vpc-0abc1234567890def"
```

Retrieve individual values after apply:

```bash
terraform output -raw vpc_id
terraform output -raw bastion_ssm_connect_command
terraform output -json private_subnets
terraform output -raw cost_report_file
```

---

## Bastion Host

When `create_bastion = true`, Terraform launches an Ubuntu 24.04 LTS EC2 instance in the first public subnet. The instance is bootstrapped by `files/bastion-csk-installer-prereqs.sh.tftpl`, which installs AWS CLI v2 and logs bootstrap steps. Terraform waits for cloud-init to finish (up to 15 minutes) via a `null_resource` SSH probe that installs AWS CLI v2 if missing (including on existing bastions), then verifies it is available.

The prereqs-created EC2 instance `Name` tag is `<prefix>-bastion`. The intended
CSK-installer naming is `<prefix>-csk-<role>`, but that separate upstream change
is currently blocked by the installer image lacking a separate naming input;
this repository does not rename installer-created instances. The
key pair, security group, and SSM resources keep their existing names. For an
already-managed bastion, the next Terraform apply changes only its `Name` tag
from `<prefix>-csk-bastion` to `<prefix>-bastion`; EC2 instance identity and
Terraform addresses remain unchanged, so this tag update does not replace the
instance. Other configuration changes or drift may produce additional plan
actions, so review the plan before applying. No apply is run automatically.
There is no dedicated bastion name override input; the resource-specific `Name`
continues to take precedence over `tags.Name`.

By default, the same gzip-compressed user-data payload installs the complete
`scripts/ccf-dns` runtime toolkit at `/home/ubuntu/ccf-dns`, including its
executable scripts, `lib/caddy-reload.sh`, and ExternalDNS example. The full
README remains in the source repository rather than consuming the constrained
EC2 user-data payload. This uses cloud-init rather than SSH provisioners, so it
also works with SSM-only access and does not require public SSH. Configure it
with:

```hcl
bastion_install_ccf_dns_scripts = true
bastion_ccf_dns_install_user    = "auto" # auto, root, ec2-user, or ubuntu
```

`auto` follows the module's current `ubuntu` SSH/admin account. Explicit
accounts install to `/root/ccf-dns`, `/home/ec2-user/ccf-dns`, or
`/home/ubuntu/ccf-dns`. If the selected account is absent on a custom AMI,
delivery is logged and skipped without failing the bootstrap. The
`bastion_ccf_dns_install_path` output reports the configured destination and is
empty when no bastion is created or installation is disabled.

Changes to toolkit content update the EC2 user-data hash. Cloud-init only runs
user data on first boot, so an existing bastion must either be replaced with
`terraform apply -replace=module.bastion.aws_instance.bastion[0]` or have
`scripts/ccf-dns` synced manually. A normal apply may update stored user data,
but it does not reinstall the toolkit on an already-bootstrapped instance.

### Pre-installed tooling

| Tool | Version / source |
|---|---|
| Docker CE | Latest from Docker apt repository; `ubuntu` user in `docker` group |
| Podman | Latest from Ubuntu apt repository; `ubuntu` user added to `podman` group when present |
| Ansible Core | `2.17.8` in shared venv at `/opt/csk-venv` (group `csk`, readable and executable by all users) |
| Ansible collections | `ansible.posix`, `ansible.utils`, `ansible.netcommon`, `community.general`, `kubernetes.core`, `community.kubernetes` |
| OpenTofu | `1.6.2` |
| ORAS CLI | `1.2.0` |
| Flux CLI | Latest via official install script |
| kubectl | `1.30` from Kubernetes apt repository |
| Helm | Latest Helm 3 via official `get-helm-3` install script |
| k9s | Latest GitHub release |
| jq | Latest from Ubuntu apt repository |
| yq | `4.44.3` from GitHub releases |
| kind | `0.26.0` from kind release artifacts |
| clusterctl | `1.9.4` from Cluster API release artifacts |
| Caddy | Latest from Caddy apt repository |
| AWS CLI v2 | Installed by cloud-init bootstrap, with a retrying readiness-probe fallback if missing |

Versions for templated tools are pinned in `local.bastion_tool_versions` in `modules/bastion/main.tf` and passed into the bootstrap script via `templatefile()`.

The shared Python venv is auto-activated for all users, including `ubuntu` and
`root`, in interactive login and Bash shells. Non-interactive shells and
already-active virtual environments are left unchanged. This configuration
is installed during instance bootstrap; existing bastions need to be updated
separately because cloud-init does not normally rerun user data.

On an existing bastion, run the following once, then start a new shell:

```bash
sudo chmod -R o+rX /opt/csk-venv
sudo tee /etc/profile.d/csk-venv.sh >/dev/null <<'EOF'
case "$-" in
  *i*) ;;
  *) return ;;
esac
if [ -z "${VIRTUAL_ENV:-}" ] && [ -r /opt/csk-venv/bin/activate ]; then
    . /opt/csk-venv/bin/activate
fi
EOF
if ! grep -qF '. /etc/profile.d/csk-venv.sh' /etc/bash.bashrc; then
  printf '\nif [ -r /etc/profile.d/csk-venv.sh ]; then\n    . /etc/profile.d/csk-venv.sh\nfi\n' | sudo tee -a /etc/bash.bashrc >/dev/null
fi
for rc in /etc/skel/.bashrc /root/.bashrc /home/ubuntu/.bashrc; do
  sudo grep -qF '# csk-venv prompt' "$rc" 2>/dev/null || sudo tee -a "$rc" >/dev/null <<'EOF'
# csk-venv prompt
if [ -n "${VIRTUAL_ENV:-}" ] && [ "${PS1#(csk-venv) }" = "${PS1}" ]; then
    PS1="(csk-venv) ${PS1}"
fi
EOF
done
```

Ubuntu's default `~/.bashrc` redefines `PS1` after activation, so the
`# csk-venv prompt` block restores the `(csk-venv)` prefix for `root`, `ubuntu`,
and newly created users.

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
# or
make ssh-bastion
```

When `bastion_ssm_only = true`, SSH key pair and ingress rules are skipped — use SSM instead.

### SSM Session Manager access

When `bastion_enable_ssm = true` (default), the bastion receives an IAM instance profile with `AmazonSSMManagedInstanceCore`, Route 53 zone discovery, and reads and CREATE/UPSERT record changes scoped to the configured hosted zones. It also permits `elasticloadbalancing:DescribeLoadBalancers` and `ec2:DescribeInstances` on `*` for load balancer and instance discovery. These actions are read-only and do not permit resource changes. Existing deployments need a reviewed Terraform plan and apply to update the role.

Route 53 discovery includes `ListHostedZones`, `ListHostedZonesByName`, and
`ListHostedZonesByVPC` on `*`, also granted to the restricted installer user when
its managed policies are enabled. These APIs require unscoped resources, but the
grant adds no record-write or VPC-association rights. Use VPC-zone discovery when
public DNS resolves but the VPC resolver returns NXDOMAIN; inspect the actual
private-zone association or Resolver rule before any targeted DNS repair.
Both policies also allow `ListTagsForResource` on configured hosted zones only;
this is read-only and does not permit changing tags.

```bash
terraform output -raw bastion_ssm_connect_command
# or
make ssm-bastion
```

No inbound SSH port is required when using SSM-only access (`bastion_ssm_only = true`).

### Operator IP auto-detection

When `bastion_include_current_ip = true` and `bastion_ssh_allowed_cidrs` is non-empty, Terraform adds your public IP to the bastion security group. Discovery uses `files/lookup-operator-public-ip.sh` with fallbacks (checkip.amazonaws.com, api.ipify.org, ifconfig.me).

If corporate network policies block those endpoints, set `bastion_operator_public_ip` manually (with or without `/32`) to skip live lookup.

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
| `bastion_install_ccf_dns_scripts` | `true` | Package and install the CCF DNS toolkit when a bastion is created |
| `bastion_ccf_dns_install_user` | `auto` | Toolkit destination account: `auto`, `root`, `ec2-user`, or `ubuntu` |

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
| EC2/ELB policy | `ccf-restricted-<prefix>-ec2-policy` — EC2, ELB, EFS, pricing, and tagged-resource discovery actions |
| Glue policy | `<prefix>-restricted-glue-policy` — read-only Glue catalog access, including `glue:GetDatabases`, across all resources without a prefix condition |
| IAM policy | `<prefix>-restricted-iam-policy` — role/policy/instance-profile management for `<prefix>-*` resources (plus AWS managed policy attach) |
| Route 53 policy | `<prefix>-restricted-route53-policy` — change records in created or referenced hosted zones |
| S3 policy | `<prefix>-restricted-s3-policy` — bucket-level reads across S3, full object permissions within the stack bucket |

The bucket-level read grant allows bucket discovery, configuration reads, and
listing object names across buckets, but does not grant object reads outside the
stack bucket. Object operations, including deletion, are allowed on objects in
the stack bucket. Bucket policies, explicit denies, and KMS permissions can
still restrict access. Existing deployments need a reviewed Terraform plan and
apply to update the managed policy.

The EC2/workload policy allows `tag:GetResources` for tagged-resource discovery.
AWS requires `Resource: "*"` for this read action, so discovery is not limited
to the stack's prefix; the statement does not allow tag changes. For an existing
deployment, use its original provisioning identity, configuration, and
workspace to review and apply the prerequisites changes. Updating source alone
does not update the attached managed policy.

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
| Parent zone in a **different AWS account** (manual) | `false` | Creates the child zone only; you add NS records in the parent account manually |
| Parent zone in a **different AWS account** (automated) | `true` + `parent_hosted_zone_role_arn` | Assumes the given role in the parent account and creates NS records automatically |
| No automatic delegation desired | `false` | Same as manual cross-account — use exported name servers |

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

### Example: parent zone in a different AWS account (manual delegation)

```hcl
prefix                   = "phnxai"
parent_hosted_zone       = "clouderapartners.click"
create_public_hosted_zone  = true
create_parent_ns_delegation = false   # parent zone managed elsewhere
create_private_hosted_zone = true
```

### Example: parent zone in a different AWS account (role-based delegation)

```hcl
prefix                      = "phnxai"
parent_hosted_zone          = "clouderapartners.click"
create_public_hosted_zone   = true
create_parent_ns_delegation = true
parent_hosted_zone_role_arn = "arn:aws:iam::123456789012:role/Route53DelegationRole"
create_private_hosted_zone  = true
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
create_vpc = true

create_public_subnet = true

private_subnets = [
  { name = "csk01-csk-private-01", cidr = "10.0.1.0/24", az = "us-east-1a", tags = {} },
  { name = "csk01-csk-private-02", cidr = "10.0.2.0/24", az = "us-east-1b", tags = {} },
]

create_bastion               = true
bastion_ssh_private_key_file = null
bastion_ssh_allowed_cidrs    = ["203.0.113.10/32"]
bastion_enable_ssm           = true
# bastion_operator_public_ip = "203.0.113.10"   # skip live IP lookup when blocked

create_s3_bucket              = true
s3_bucket_name                = "ccf-artifacts"
s3_bucket_advanced_features   = false

create_iam_user     = true
create_iam_policies = true

create_efs = true

write_csk_prereqs_json   = true
write_cost_report        = true
cost_use_dynamic_pricing = true

parent_hosted_zone           = "clouderapartners.click"
create_public_hosted_zone    = true
create_parent_ns_delegation  = true    # set false if parent zone is in another AWS account
# parent_hosted_zone_role_arn = "arn:aws:iam::PARENT_ACCOUNT:role/Route53DelegationRole"
create_acm_certificate       = false   # set true for wildcard ACM cert + DNS validation
create_private_hosted_zone   = true
# When create_*_hosted_zone = false, uncomment and set existing_*_hosted_zone_id in tfvars
```

Private-only deployment (VPN/DirectConnect):

```hcl
prefix     = "csk01"
aws_region = "us-east-1"

create_vpc        = false
existing_vpc_id   = "vpc-0123456789abcdef0"
vpc_cidr          = "10.10.0.0/16"   # ignored; subnets below must fit the existing VPC

create_public_subnet = false
create_bastion       = false

private_subnets = [
  { name = "csk01-csk-private-01", cidr = "10.10.1.0/24", az = "us-east-1a", tags = {} },
  { name = "csk01-csk-private-02", cidr = "10.10.2.0/24", az = "us-east-1b", tags = {} },
]
```

Private-only deployment (new VPC):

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

## CSK Prerequisites JSON

When `write_csk_prereqs_json = true` (default), Terraform writes `<prefix>-csk-prereqs.json` locally after apply. The file contains a structured bundle of VPC, subnet, security group, EFS, S3, IAM, Route 53, ACM, and bastion values intended for downstream CSK/CCF installers.

| Property | Details |
|---|---|
| File path | `<prefix>-csk-prereqs.json` (gitignored, mode `0600`) |
| Output reference | `terraform output csk_prereqs_json_file` |
| Disable | Set `write_csk_prereqs_json = false` |

The full JSON object is **not** echoed in `terraform apply` output — only the file path is exported, to keep apply logs readable.

Example structure:

```json
{
  "prefix": "phnxai",
  "aws_region": "us-east-1",
  "vpc": { "id": "vpc-...", "cidr": "10.0.0.0/16" },
  "private_subnets": [{ "id": "subnet-...", "name": "phnxai-csk-private-01", "az": "us-east-1a" }],
  "intra_cluster_security_group_id": "sg-...",
  "bastion": { "instance_id": "i-...", "ip": "...", "ssm_connect_command": "aws ssm start-session ..." }
}
```

---

## Cost Estimate Report

**Preferred:** [Offline cost report v1](cost-report.md) generates reconciling
TXT/JSON/CSV from saved Terraform inventory and recorded AWS pricing/Cost Explorer
exports, with explicit unknowns, coverage and separate actuals. It does not
query accounts or provision. The interface below is retained for compatibility
only and is explicitly labeled **deprecated/incomplete**.

When `write_cost_report = true` (default), Terraform writes `<prefix>-cost-report.txt` after apply with **estimated** on-demand costs for resources this module provisions.

| Property | Details |
|---|---|
| File path | `<prefix>-cost-report.txt` (gitignored, mode `0600`) |
| Output reference | `terraform output cost_report_file` |
| Disable | Set `write_cost_report = false` |

The report includes per-component and **total** estimates for:

| Period | Calculation |
|---|---|
| **Per hour** | Sum of hourly-rated resources + monthly storage/zone fees ÷ 730 |
| **Per day** | Hourly × 24 |
| **Per week** | Hourly × 168 |
| **Per month** | Hourly × 730, or direct monthly fees (Route 53, EFS, S3, EBS) |

**Components estimated** (when enabled): NAT Gateway (+ assumed data processing), in-use public IPv4 addresses for NAT EIPs and the bastion (whether its address is an EIP or auto-assigned), bastion EC2 and root EBS, EFS Standard storage, S3 Standard storage, and Route 53 hosted zones at the first-25-zones tier. VPC, subnets, route tables, internet gateways, security groups, IAM resources, EFS mount targets, and ACM public certificates have no direct charge.

**Not included:** CSK/CCF worker nodes, load balancers, public Route 53 DNS queries, S3 requests, optional EFS throughput/data access, EC2 CPU credits, internet data transfer, CloudWatch, or resources created by downstream installers.

Legacy live pricing retains `cost_use_dynamic_pricing = true` by default for compatibility. Set false to prevent live lookup. It requires **AWS CLI**, **jq**, and `pricing:GetProducts` at plan/apply time. Lookup errors/missing prices retain legacy fallback behavior, now with explicit stderr warnings; no new billing input is required by plan/apply/destroy. Disabled live pricing uses unverified static us-east-1 constants. Neither legacy mode is a complete or source-traceable total; prefer [offline v1](cost-report.md).

Adjust storage/data assumptions via `cost_assumed_nat_data_gb_month`, `cost_assumed_efs_storage_gb`, and `cost_assumed_s3_storage_gb`. This is an estimate only — use **AWS Cost Explorer** for actual billed amounts.

Example report header:

```text
Region       : us-east-1
Price source : aws-pricing-api
Price region : US East (N. Virginia)
Dynamic API  : true
```

Example:

```bash
cat $(terraform output -raw cost_report_file)
```

---

## Developer Tooling

### Makefile targets

| Target | Description |
|---|---|
| `make init` | `terraform init` |
| `make fmt` / `make fmt-check` | Format or check Terraform formatting |
| `make validate` | `terraform init` + `terraform validate` |
| `make plan` / `make apply` / `make destroy` | Standard Terraform workflow |
| `make output-json` | `terraform output -json` |
| `make ssh-bastion` | Run `bastion_ssh_login_command` from state |
| `make ssm-bastion` | Run `bastion_ssm_connect_command` from state |
| `make docs` | Regenerate `docs/terraform-docs.md` via terraform-docs |

### Pre-commit hooks

Install and run locally:

```bash
pip install pre-commit   # or brew install pre-commit
pre-commit install
pre-commit run --all-files
```

Hooks: `terraform_fmt`, `terraform_validate` (no backend), `terraform_docs`, and `shellcheck` on the bastion bootstrap template.

### CI

GitHub Actions (`.github/workflows/terraform.yml`) runs on push/PR to `main`: `terraform fmt -check`, `terraform init -backend=false`, `terraform validate`, and shellcheck on the bastion bootstrap script.

### Remote state backend (optional)

Before using this template, complete the [backend checklist](#optional-backend-checklist), including Terraform >= 1.10 for native S3 locking.

For team or production use, configure the backend before initialization:

```bash
cp backend.tf.example backend.tf
vi backend.tf
terraform init
# For an intentional existing-state migration instead, after a secure backup:
# terraform init -migrate-state
```

Uses S3 native locking (`use_lockfile = true`; requires Terraform `>= 1.10`).

---

## Optional helper scripts (`scripts/`)

Shell scripts for **manual** DNS and Route 53 tasks outside Terraform (not
invoked by this module). Prefer this module's Terraform variables for new
deployments. Operators must choose either Terraform or scripts as the lifecycle
owner for a zone/record; never run both against the same resources.

The supported CCF toolkit is documented in
[`scripts/ccf-dns/README.md`](../scripts/ccf-dns/README.md). It accepts
validated flags rather than source edits, uses standard AWS CLI profile/SSO/role
resolution, reuses unique exact-match hosted zones, requires `--yes` for writes,
and supports `--dry-run`. It includes first-class AWC core and AWC Data Services
(DS, not DNSSEC) workflows plus repeated private `--fqdn` aliases. Start with
each script's `--help`.

Use Bash 4.4+, AWS CLI v2, and `jq`. Dry runs still query AWS, so verify
`aws sts get-caller-identity`, the resolved public/private zone type, account,
region, records, and proxy targets before a separate authorized write run.

The public helper generates Caddy snippets and validates the main Caddyfile
before reloading the service when writing to the live snippet directory.
Upstream TLS verification remains enabled by default. The legacy source
behavior is available only through the explicitly warned
`--tls-insecure-skip-verify` flag.

The organized toolkit replaces the former hard-coded top-level CCF/AWC DNS
scripts. All environment-specific domains, addresses, zone IDs, and upstream
targets are supplied at runtime.

---

## Provider Requirements

| Provider | Version |
|---|---|
| `hashicorp/aws` | `>= 5.0.0` |
| `hashicorp/tls` | `>= 4.0` |
| `hashicorp/local` | `>= 2.4` |
| `hashicorp/null` | `>= 3.0` |
| `hashicorp/external` | `>= 2.3` |

Terraform `>= 1.3` (or OpenTofu `>= 1.6`). Provider versions are pinned in `.terraform.lock.hcl`, which is committed so `terraform init` resolves the same versions across machines and CI.

---

## Authors

- **Kuldeep Sahu** — [ksahu@cloudera.com](mailto:ksahu@cloudera.com)
- **Yash Gulati** — [ygulati@cloudera.com](mailto:ygulati@cloudera.com)

Additional credits to **Jim Enright** ([jenright@cloudera.com](mailto:jenright@cloudera.com)) for baseline code and foundational ideas.

---

## License

Copyright 2025 Cloudera, Inc. Licensed under the [Apache License, Version 2.0](https://www.apache.org/licenses/LICENSE-2.0).

# AWS CSK & CCF Prerequisites — Detailed Operator Reference

> **Detailed reference:** The previous root README is preserved here. Start with the [AWS runbook](../README.md); see also the [full historical reference](README-full-reference.md).

**One `terraform apply` to stand up the AWS network, DNS, storage, IAM, and optional bastion your Cloudera CSK/CCF install needs.**

This module is **step 1** of the CSK/CCF workflow. It provisions VPC networking and supporting infrastructure, then exports everything downstream installers (`csk-cluster-manager`, `ccf-install`) consume — as Terraform outputs and a local `<prefix>-csk-prereqs.json` bundle.

> **Need the full deep-dive?** The complete pre-restructure documentation (all tables, dependency rules, and extended sections) lives in [docs/README-full-reference.md](README-full-reference.md).

---

## Table of contents

- [Start here](#start-here)
- [Official Cloudera references](#official-cloudera-references)
- [Quick Start](#quick-start)
- [Grafana dashboards](#grafana-dashboards)
- [Deployment models](#deployment-models)
- [What gets created](#what-gets-created)
- [Architecture](#architecture)
- [Example configuration](#example-configuration)
- [Outputs](#outputs)
- [Bastion host](#bastion-host)
- [IAM resources](#iam-resources)
- [Hosted CCF cloud credentials](#hosted-ccf-cloud-credentials)
- [Route 53 hosted zones](#route-53-hosted-zones)
- [CSK prerequisites JSON](#csk-prerequisites-json)
- [Cost estimate report](#cost-estimate-report)
- [Existing VPC mode](#existing-vpc-mode)
- [Variable rules](#variable-rules)
- [Input variables](#input-variables)
- [Developer tooling](#developer-tooling)
- [Optional helper scripts](#optional-helper-scripts-scripts)
- [Provider requirements](#provider-requirements)
- [Authors](#authors)
- [License](#license)

---

## Start here

| If you want to… | Jump to |
|---|---|
| Deploy in ~5 minutes | [Quick Start](#quick-start) |
| Edit configuration before running | [Pre-run configuration checklist](README-full-reference.md#pre-run-configuration-checklist) |
| Pick VPN vs public internet | [Deployment models](#deployment-models) |
| Use an existing VPC | [Existing VPC mode](#existing-vpc-mode) |
| See what Terraform creates | [What gets created](#what-gets-created) |
| Architecture & run flows | [Architecture](#architecture) |
| Connect to the bastion | [Bastion host](#bastion-host) |
| Full variable reference | [Input variables](#input-variables) |
| Troubleshoot plan errors | [Variable rules](#variable-rules) |
| Import the Grafana monitoring dashboard | [Grafana dashboards](#grafana-dashboards) |
| Full deep-dive documentation | [docs/README-full-reference.md](README-full-reference.md) |
| Release history | [Changelog](../CHANGELOG.md) |
| Security findings, inbound safeguards and IAM migration | [Before/after audit](../SECURITY-REVIEW.md) · [Migration](security-hardening.md) |
| End-to-end automation, validation, teardown and coverage | [AWS provisioning runbook](provisioning-runbook.md) |
| AWS Console / CLI creation with copy/paste inputs | [Manual creation runbook](manual-creation.md) |
| Source-traceable offline TXT/JSON/CSV costs and billed costs | [Cost report v1](cost-report.md) |

---

## Official Cloudera references

For Cloudera Anywhere Cloud (AWC) 2.0, review the
[infrastructure overview](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/awc-setting-up-infrastructure-overview.html),
[AWS requirements](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/ccf-aws-aws-requirements.html),
and [preparation of CCF for AWC](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/awc-preparing-ccf-for-awc.html).

For Cloudera Cloud Factory (CCF) 2.0, consult the official
[AWS requirements](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-aws-aws-requirements.html)
and [common non-air-gapped installation prerequisites](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-prereq-prerequisites-for-installing-cloudera-cloud-factory.html).

For the Cloudera Service for Kubernetes (CSK) layer, see the
[CSK cluster prerequisites for air-gapped CCF 2.0 installations](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-prereq-ag-cloudera-service-for-kubernetes-cluster-for-cloudera-cloud-factory.html).

Cloudera's documentation for your product and version is authoritative; this
deployer may not cover every requirement. The CCF references alone are not a
complete set of AWC requirements.

---

## Quick Start

Public subnets never receive `kubernetes.io/role/internal-elb` from this module,
even if supplied in global `tags` or `public_subnets[].tags`. A reviewed
plan/apply removes an existing managed public-subnet copy. Private subnets retain
their existing `enable_private_subnet_internal_elb_tag` behavior. LCM may also
write subnet tags independently; the E2E installer's post-install reconciliation
removes the public copy without re-creating the cluster.

When EFS is enabled, the existing restricted EC2/workload managed policy also
allows `elasticfilesystem:TagResource` on this stack's exact filesystem ARN.
This supports the downstream installer's cost-tagging step without granting EFS
tagging across the account. With EFS disabled, no tagging grant is emitted.
Existing installations need a reviewed prerequisites plan/apply using the
original provisioning identity and workspace; pulling source alone does not
update the restricted user's IAM policy.

The restricted S3 policy grants bucket-level Get/List permissions across buckets
for AWC, including discovery, configuration reads, and object-name listing.
It does not grant object reads outside the stack bucket. Full object permissions
are scoped to the stack bucket's objects; `s3:PutBucketTagging` remains scoped to
the stack bucket. Existing deployments need a reviewed plan and apply to update
the policy.

The restricted EC2/workload policy also allows `tag:GetResources` for tagged
resource discovery. AWS requires `Resource: "*"` for this read action, so
discovery is not limited to the stack's prefix; it does not grant tag changes.
Existing installations require a reviewed prerequisites plan/apply with the
original provisioning identity, configuration, and workspace to update the
managed policy; pulling source alone does not update the user's permissions.

**Prerequisites:** Terraform `>= 1.3` (or OpenTofu `>= 1.6`), AWS credentials with permissions for enabled resources, AWS CLI + jq for legacy dynamic cost pricing (default on; set `cost_use_dynamic_pricing = false` to avoid live lookup), and curl for operator IP auto-detection. Offline v1 cost reporting needs only Python 3.9+. The optional S3 backend template needs Terraform `>= 1.10`.

**Before any plan/apply:** follow the [pre-run configuration checklist](README-full-reference.md#pre-run-configuration-checklist) for AWS authentication, actual input names, conditional settings, backend setup, and generated-file handling. This module uses **Terraform `.tfvars` files, not an `.env` file**. The sample enables chargeable optional resources; do not run it unchanged. Examples below use `coetest` as a concrete prefix: replace it consistently with your own unique 4–10 character prefix.

### Recommended — Makefile + per-prefix workspace

One environment per `PREFIX`. The Makefile **auto-creates or selects** a Terraform workspace named `<PREFIX>` on `init-config`, `init`, `plan`, and `apply` — so state is isolated per deployment.

The wrappers need Bash 4.4+ (`mapfile -d`; macOS's bundled Bash 3.2 is insufficient) and a `terraform` executable on `PATH`. For OpenTofu-only installations, use the direct flow with `tofu` in place of `terraform`.

```bash
git clone https://github.com/kuldeepsahu1105/terraform-cldr-csk-prereqs-aws-deployer.git
cd terraform-cldr-csk-prereqs-aws-deployer

make help
make init-config PREFIX=coetest
vi terraform.tfvars.coetest
# Complete the linked checklist before continuing.

make show-config PREFIX=coetest
make fmt-check
make validate PREFIX=coetest
make plan PREFIX=coetest
# Review the plan and confirm the account, workspace, and intended resources.
make apply PREFIX=coetest
```

In `vi`, press `i` to edit, then `Esc`, `:wq`, `Enter` to save and quit; `Esc`, `:q!`, `Enter` quits without saving. `make init-config` initializes the backend and creates/selects a workspace but does not provision infrastructure. Configure an optional backend **before** running it.

Existing checkouts can keep their old directory name. Keep the original Terraform
backend, workspace, state files, prefix, and provisioning identity when upgrading;
a fresh clone does not contain local state or configuration. The legacy cost
report retains its old generator label to avoid changing a Terraform-managed file
solely for repository branding.

For the [AWS E2E automation](https://github.com/kuldeepsahu1105/cldr-awc-aws-e2e-automation),
missing per-prefix tfvars are located via `AWC_E2E_ROOT` first, then
`~/cldr-awc-aws-e2e-automation`, then the legacy
`~/cldr-awc-e2e-automation` checkout. The helper only suggests a copy; it does
not copy the file or migrate state.

### Direct Terraform commands (per-prefix workspace)

Use this if you prefer raw Terraform. **Create a workspace named after your prefix** so each deployment gets its own state file.

```bash
cp terraform.tfvars.sample terraform.tfvars.coetest
vi terraform.tfvars.coetest
# Set prefix = "coetest" and complete the linked checklist.

terraform init

# Dedicated workspace per deployment (same as PREFIX in Make)
terraform workspace list
terraform workspace new coetest      # first time for this prefix
# terraform workspace select coetest # use when the workspace already exists

terraform fmt -check -recursive
terraform validate
terraform plan  -var-file=terraform.tfvars.coetest
# Review the plan before authorizing apply.
terraform apply -var-file=terraform.tfvars.coetest
```

Or run `make init-config PREFIX=<name>` first — it creates `terraform.tfvars.<name>` **and** runs `terraform workspace new <name>` (or selects it if it already exists) — then use the Terraform commands above.

> **Why a named workspace?** Terraform stores separate state per workspace under `terraform.tfstate.d/<name>/`. Using `<name>` = your `prefix` keeps multiple deployments (e.g. `coepse`, `csk01`) isolated in one repo checkout.

### Legacy single-file flow (`terraform.tfvars` only)

For a **single** deployment with one shared `terraform.tfvars`, use raw Terraform and explicitly select **`default`**. This does not isolate state when you add a second environment later. Do not use the Make wrappers for this legacy path: they infer `PREFIX` from the active workspace or `terraform.tfvars` and may then require `terraform.tfvars.<prefix>`.

```bash
cp terraform.tfvars.sample terraform.tfvars
vi terraform.tfvars
# Complete the linked checklist.

terraform init
terraform workspace select default
terraform fmt -check -recursive
terraform validate
terraform plan
# Review the plan before authorizing apply.
terraform apply
```

For multiple environments, use the **per-prefix workspace** flow above instead of sharing `default`.

### After apply — three things to grab

```bash
# 1. Structured bundle for downstream installers (default: on)
terraform output -raw csk_prereqs_json_file
# Hand the generated file to the installer securely; do not edit it.

# 2. Connect to bastion (when create_bastion = true)
terraform output -raw bastion_ssm_connect_command
terraform output -raw bastion_ice_connect_command
terraform output -raw bastion_ssh_login_command
# Or via Make:
make show-bastion PREFIX=<name>
make ssm-bastion PREFIX=<name>    # Session Manager
make ice-bastion PREFIX=<name>    # EC2 Instance Connect (no PEM)
make ssh-bastion PREFIX=<name>    # SSH + PEM

# 3. Legacy incomplete cost estimate (default: on; not actual billed costs)
cat $(terraform output -raw cost_report_file)
# Source-traceable TXT/JSON/CSV from saved exports, no cloud calls:
# make cost-report PREFIX=coetest INVENTORY=... PRICES=... COST_CONFIG=... BILLING=...
# See docs/cost-report.md for exact formats and commands.
```

Pass outputs or the JSON file into `csk-cluster-manager` and `ccf-install` for the next phase.

> **Prefix matters:** Pick one `prefix` (4–10 chars) and reuse it everywhere — downstream CSK, CCF, and AWC resources **must** match it or the restricted IAM user will hit `AccessDenied`. See [IAM resources](#iam-resources).

---

## Grafana dashboards

The portable [Cloudera platform overview dashboard](../dashboards/grafana/README.md) covers Kubernetes health, alerts, and CPU and memory usage.

---

## Deployment models

Pick the connectivity pattern that matches your environment. Everything else (EFS, S3, DNS, IAM, JSON export) works the same.

### Model A — Public internet (most common)

Best when you need outbound internet from private subnets and an operator jump host with pre-installed CSK/CCF tooling.

```hcl
create_public_subnet = true
create_bastion       = true    # Ubuntu 26.04 + Docker, kubectl, Helm, Ansible, OpenTofu, Caddy, …
bastion_enable_ssm   = true    # Session Manager — no inbound SSH required
```

Creates: Internet Gateway, public subnets, NAT Gateways, optional bastion with SSM and/or SSH.

### Model B — VPN / DirectConnect (private-only)

Best when routing is handled by your corporate network and you do not want public-facing resources.

```hcl
create_public_subnet = false
create_bastion       = false
```

Creates: private subnets + intra-cluster security group only. No IGW, NAT, EIPs, or bastion.

### Model C — Existing VPC

Reuse a shared VPC instead of creating a new one. Set `create_vpc = false` and `existing_vpc_id`. All other flags behave the same — see [Existing VPC mode](#existing-vpc-mode) for CIDR and IGW caveats.

---

## What gets created

**Always**

- VPC (new) **or** lookup of `existing_vpc_id`
- Private subnets (optionally tag `kubernetes.io/role/internal-elb=1` via `private_subnets[].tags` if your LB controller requires it)
- Private route tables
- Intra-cluster security group (self-referencing pod/node traffic)

**When you enable flags**

| Enable | You get |
|---|---|
| `create_public_subnet` | IGW, public subnets, NAT Gateways, EIPs |
| `create_bastion` | Ubuntu 26.04 EC2 jump host, SSH key (optional), SSM profile |
| `create_efs` | Encrypted EFS + mount targets in every private subnet |
| `create_s3_bucket` | `<prefix>-<s3_bucket_name>` bucket for artifacts/backups |
| `s3_bucket_advanced_features` | Versioning, SSE-S3, public access block, lifecycle |
| `create_iam_user` + `create_iam_policies` | Scoped IAM user + 5 CCF/CSK policies + local credentials CSV |
| `enable_hosted_ccf_registration` | Isolated hosted CCF AWS credential handoff/transport (default off) |
| `create_public_hosted_zone` | Public Route 53 zone `<prefix>.<parent>` |
| `create_private_hosted_zone` | VPC-associated private zone (same DNS name) |
| `create_parent_ns_delegation` | NS records in parent zone (same or cross-account) |
| `create_acm_certificate` | Wildcard ACM cert with DNS validation |
| `write_csk_prereqs_json` | Local `<prefix>-csk-prereqs.json` for installers |
| `write_cost_report` | Legacy incomplete `<prefix>-cost-report.txt`; source-traceable v1 via `make cost-report` |

**Bastion tooling (when enabled):** Docker, Podman, Ansible, OpenTofu, ORAS, Flux, kubectl, Helm, k9s, jq, yq, kind, clusterctl, Caddy, AWS CLI v2 — installed via cloud-init; Terraform waits up to ~15 min for readiness.

**Local artifacts (gitignored):** `<prefix>-bastion-ssh-key.pem`, `<prefix>-iam-credentials.csv`, `<prefix>-csk-prereqs.json`, `<prefix>-cost-report.txt`.

---

## Architecture

### AWS infrastructure (what Terraform builds)

The root module remains the stable public interface: all existing variables, outputs,
defaults, generated files, naming conventions, scripts, and Make targets are preserved.
`main.tf` now composes focused implementation modules:

| Module | Responsibility |
|---|---|
| `modules/network` | VPC lookup/creation, subnets, routing, NAT, and intra-cluster security group |
| `modules/identity` | Restricted IAM user, policies, attachments, and credentials CSV |
| `modules/storage` | S3 bucket and optional hardening |
| `modules/dns` | Public/private Route 53 zones, delegation, and ACM validation |
| `modules/bastion` | Bastion EC2, SSH/SSM access, key material, and readiness |
| `modules/efs` | Optional encrypted EFS, NFS security group, and mount targets |
| `modules/hosted_ccf_registration` | Optional hosted CCF credential handoff or external transport |

Generated artifacts still use the repository root. `moved.tf` maps every former root
resource address to its child-module address, so upgrading an existing state does not
recreate infrastructure solely because of this refactor. Keep those blocks until all
managed workspaces have applied the migration.

The diagram shows possible resources, not a single required deployment.
Solid arrows in the VPC show the optional outbound route; dashed links show
associations or optional access.

```mermaid
flowchart LR
    Operator["Operator"] --> TF["Terraform root modules"]
    TF --> Network["Network: new or existing VPC"]
    TF -.-> IAM["Optional IAM user and policies"]
    TF -.-> S3["Optional S3 bucket"]
    TF -.-> DNS["Optional Route 53 zones and ACM"]
    TF -.-> Export["Optional local JSON and cost report"]
    TF -.-> Registration["Optional hosted CCF handoff"]

    subgraph VPC["VPC: created or existing"]
        Private["Private subnets and route tables"]
        SG["Intra-cluster security group"]
        subgraph Public["Optional public networking"]
            NAT["NAT gateways and EIPs"]
            IGW["Internet gateway"]
            Bastion["Optional bastion"]
        end
        Mount["Optional EFS mount targets"]
        Workers["CSK / CCF workloads<br/>(downstream installers)"]
    end

    Network --> Private
    Network --> SG
    Private -->|"when public networking enabled"| NAT --> IGW --> Internet["Internet"]
    Private -.-> Mount
    Private -.-> Workers
    SG -.-> Workers
    Bastion -.-> Workers
    Operator -.->|"configured SSM, ICE or SSH"| Bastion
    VPN["External VPN / DirectConnect<br/>(if configured separately)"] -.-> Private
    EFS["Optional EFS filesystem"] --- Mount
    DNS -.->|"private zone association"| VPC
```

### How to run — Makefile flow (recommended)

One `PREFIX` = one `terraform.tfvars.<prefix>` file + one Terraform workspace + isolated state.

```mermaid
flowchart TD
    START([Start]) --> HELP["make help"]
    HELP --> INITCFG["make init-config PREFIX=&lt;name&gt;<br/>creates tfvars + workspace"]
    INITCFG --> EDIT["Edit terraform.tfvars.&lt;name&gt;<br/>prefix · region · bastion · DNS · Owner"]
    EDIT --> SHOW["make show-config PREFIX=&lt;name&gt;<br/>pre-flight checklist"]
    SHOW --> PLAN["make plan PREFIX=&lt;name&gt;<br/>auto-select workspace"]
    PLAN --> REVIEW{"Review plan, account and workspace"}
    REVIEW -->|approved| APPLY["make apply PREFIX=&lt;name&gt;"]
    APPLY --> OUT["Outputs + local files"]
    OUT -.-> JSON["Optional &lt;prefix&gt;-csk-prereqs.json"]
    OUT -.-> COST["Optional &lt;prefix&gt;-cost-report.txt"]
    OUT -.-> BAST["Configured bastion connection outputs"]
    JSON --> NEXT["csk-cluster-manager · ccf-install"]
    BAST --> CONNECT["make ssm-bastion · ice-bastion · ssh-bastion"]
```

### How to run — direct Terraform flow

Same isolation as Make: workspace name = prefix, var-file = `terraform.tfvars.<prefix>`.

```mermaid
flowchart TD
    START([Start]) --> COPY["cp terraform.tfvars.sample<br/>terraform.tfvars.&lt;name&gt;"]
    COPY --> EDIT["Edit tfvars"]
    EDIT --> TINIT["terraform init"]
    TINIT --> TWS{"Workspace exists?"}
    TWS -->|no| TNEW["terraform workspace new &lt;name&gt;"]
    TWS -->|yes| TSEL["terraform workspace select &lt;name&gt;"]
    TNEW --> TPLAN["terraform plan -var-file=terraform.tfvars.&lt;name&gt;"]
    TSEL --> TPLAN
    TPLAN --> REVIEW{"Review plan, account and workspace"}
    REVIEW -->|approved| TAPPLY["terraform apply -var-file=terraform.tfvars.&lt;name&gt;"]
    TAPPLY --> OUT["Terraform outputs · optional local files"]
    OUT --> NEXT["Downstream CSK / CCF installers"]
```

### End-to-end CSK / CCF workflow

Where this module sits in the larger install path.

```mermaid
flowchart LR
    A["1. Review and apply<br/>prerequisites"] --> B["2. Terraform outputs"]
    A -.-> JSON["Optional prerequisites JSON"]
    A -.-> CSV["Optional IAM credentials CSV"]
    B --> D["3. Downstream CSK / CCF installers"]
    JSON -.-> D
    CSV -.-> D
    Bastion["Optional bastion"] -.-> D
    D --> Workloads["CSK / CCF workloads"]
    Workloads -.-> DNS["Optional manual DNS and Caddy tools<br/>only for records outside Terraform"]
```

**Key relationships**

- **Private subnets** are always created; NAT exists only when `create_public_subnet = true`.
- **Bastion** sits in the first public subnet, carries bastion + intra-cluster security groups, and supports **SSM**, **EC2 Instance Connect**, and **SSH**.
- **EFS mount targets** land in every private subnet when `create_efs = true`.
- **IAM policies** scope EC2/ELB to the VPC, IAM to `<prefix>-*` names, Route 53 to created/referenced zones, S3 to the created bucket.
- **Makefile** wraps Terraform: `PREFIX=<name>` selects `terraform.tfvars.<name>`, creates/selects workspace `<name>`, and runs plan/apply with the correct `-var-file`.

<details>
<summary><strong>Repository layout</strong> (click to expand)</summary>

```
terraform-cldr-csk-prereqs-aws-deployer/
├── main.tf, moved.tf, prereqs_json.tf, cost_report.tf
├── variables.tf, outputs.tf, provider.tf
├── modules/                      # network, identity, storage, dns, bastion, efs
├── terraform.tfvars.sample    # start here for configuration
├── Makefile                     # init, plan, apply, ssh-bastion, ice-bastion, ssm-bastion
├── backend.tf.example           # optional remote state
├── files/                       # bastion bootstrap, IP/pricing lookup scripts
└── scripts/                     # optional manual DNS helpers (not run by Terraform)
```

| Component | File |
|---|---|
| Root composition and compatibility | `main.tf`, `moved.tf` |
| VPC & networking | `modules/network` |
| S3 | `modules/storage` |
| Bastion | `modules/bastion` |
| EFS | `modules/efs` |
| IAM | `modules/identity` |
| DNS zones and ACM | `modules/dns` |
| Prerequisites JSON | `prereqs_json.tf` |
| Cost report | `cost_report.tf` |

</details>

---

## Example configuration

Copy `terraform.tfvars.sample` and adjust. Two common profiles:

<details>
<summary><strong>Full deployment</strong> — public tier, bastion, storage, IAM, DNS</summary>

```hcl
prefix     = "csk01"
aws_region = "us-east-1"

create_public_subnet = true
create_bastion       = true
bastion_enable_ssm   = true
# bastion_ssh_allowed_cidrs = ["203.0.113.10/32"]

create_efs         = true
create_s3_bucket   = true
s3_bucket_name     = "ccf-artifacts"

create_iam_user     = true
create_iam_policies = true

parent_hosted_zone          = "clouderapartners.click"
create_public_hosted_zone   = true
create_private_hosted_zone  = true
create_parent_ns_delegation = true   # false if parent zone is in another account

write_csk_prereqs_json   = true
write_cost_report        = true
```

</details>

<details>
<summary><strong>Private-only</strong> — VPN/DirectConnect, no public resources</summary>

```hcl
prefix     = "csk01"
aws_region = "us-east-1"
vpc_cidr   = "10.10.0.0/16"

create_public_subnet = false
create_bastion       = false
```

</details>

<details>
<summary><strong>Existing VPC</strong> — shared network foundation</summary>

```hcl
create_vpc      = false
existing_vpc_id = "vpc-0123456789abcdef0"
prefix          = "csk01"
aws_region      = "us-east-1"

# Use explicit CIDRs that fit inside the VPC and do not overlap existing subnets
private_subnets = [
  { name = "csk01-csk-private-01", cidr = "10.0.101.0/24", az = "us-east-1a", tags = {} },
]
create_public_subnet = true   # false if VPC already has an IGW
```

</details>

---

## Outputs

After apply, Terraform prints outputs and (by default) writes local files. Disabled features return `""`, empty collections, or `null` for zone objects.

| Output | When populated | Use it for |
|---|---|---|
| `vpc_id`, `vpc_cidr`, `private_subnets` | Always | Downstream cluster placement |
| `public_subnets` | Public tier enabled | Bastion / load balancer subnets |
| `bastion_*` | `create_bastion = true` | SSH, EC2 Instance Connect, SSM, instance ID |
| `efs_id` | `create_efs = true` | Shared storage mount |
| `s3_bucket_*` | S3 enabled + name set | Artifact/backup bucket |
| `iam_user_name`, `iam_policy_names` | IAM enabled | Restricted deployer credentials |
| `route53_*` | Respective zone flags | DNS delegation and records |
| `acm_certificate_arn` | ACM + public zone | TLS for ingress |
| `csk_prereqs_json_file` | Default on | **Primary handoff to installers** |
| `cost_report_file` | Default on | Estimated monthly run cost |

<details>
<summary><strong>Example apply output</strong> (placeholder IDs)</summary>

```bash
Outputs:

acm_certificate_arn = ""
bastion_allowed_cidrs = tolist(["203.0.113.10/32", "203.0.113.11/32"])
bastion_instance_id = "i-0123456789abcdef0"
bastion_ip = "203.0.113.50"
bastion_ssm_connect_command = "aws ssm start-session --target i-0123456789abcdef0 --region us-west-1"
csk_prereqs_json_file = "./coepse-csk-prereqs.json"
cost_report_file = "./coepse-cost-report.txt"
efs_id = "fs-0abc1234567890def"
iam_user_name = "coepse-csk-ccf-awc-restricted"
private_subnets = [{ "id" = "subnet-0abc...", "name" = "coepse-csk-private-01" }]
route53_public_zone = { "id" = "Z0EXAMPLEPUBLIC01", "name" = "coepse.clouderapartners.click" }
s3_bucket_name = "ccf-coepse-ccf-artifacts"
vpc_id = "vpc-0abc1234567890def"
vpc_cidr = "10.0.0.0/16"
```

```bash
terraform output -raw vpc_id
terraform output -raw bastion_ssm_connect_command
terraform output -json private_subnets
```

</details>

> The full `csk_prereqs` object is **not** printed during apply (keeps logs readable). Use the JSON file.

---

## Bastion host

**Persistent host protection:** newer AMI discovery and bootstrap changes never upgrade an existing
bastion. Terraform blocks replacement and destruction, EC2 API termination
protection is enabled, and the root volume is retained on termination. A reviewed
normal apply adopts these settings in place on an existing host; source updates
alone do not change AWS. See [bastion preservation](../modules/bastion/README.md#bastion-preservation)
for backup and intentional maintenance requirements.

When `create_bastion = true`, Terraform launches the newest matching Canonical Ubuntu 26.04 LTS image in the first public subnet, bootstraps CSK/CCF tooling via cloud-init, and waits for readiness (AWS CLI v2 check).
By default, the bastion receives a dedicated Elastic IP for a stable public address; set `bastion_use_eip = false` to use the instance's automatically assigned address instead.
Enabling this for an existing bastion changes its public IP and can interrupt SSH and DNS until references are updated. Disabling an existing EIP may leave the instance without a public IP; review the plan and restore connectivity before removing it.

### Connect

```bash
terraform output -raw bastion_ssm_connect_command   # recommended
make ssm-bastion

terraform output -raw bastion_ice_connect_command   # EC2 Instance Connect (no local PEM)
make ice-bastion

terraform output -raw bastion_ssh_login_command     # SSH + terraform PEM
make ssh-bastion
```

| Method | Requires | Operator IAM (your AWS profile) |
|---|---|---|
| SSM | `bastion_enable_ssm = true` | `ssm:StartSession` on the bastion instance |
| EC2 Instance Connect | SSH enabled (`bastion_ssm_only = false`), port 22 reachable | `ec2-instance-connect:SendSSHPublicKey`, `ec2:DescribeInstances` |
| SSH + PEM | `bastion_ssm_only = false` | Local `<prefix>-bastion-ssh-key.pem` |

Set `bastion_ssm_only = true` for Session Manager only — no SSH key or inbound port 22.

### Pre-installed tools

Docker · Podman · Ansible 2.20 (Ubuntu 26.04) / 2.17 (older image overrides) · OpenTofu 1.6 · ORAS · Flux · kubectl (current stable) · Helm · k9s · jq · yq · kind · clusterctl · Caddy · AWS CLI v2

Versions are pinned in `local.bastion_tool_versions` (`modules/bastion/main.tf`). The shared Python venv at `/opt/csk-venv` auto-activates for all users in interactive login and Bash shells. Existing bastions need a separate update because cloud-init does not normally rerun user data.
The bootstrap installs `python3-venv` for the image's default Python. Ubuntu
26.04 uses Python 3.14 and Ansible Core 2.20.11; explicit older-image selections
retain Ansible Core 2.17.8. Both AMI and user-data changes are ignored on existing
instances; choosing a new default does not reinstall or reboot a populated host.

New bastions enable **automatic Ubuntu mirror failover by default**, for both
repository metadata and package (`.deb`) downloads. The preferred hosts remain
`https://archive.ubuntu.com/ubuntu` and `https://security.ubuntu.com/ubuntu`;
`https://azure.archive.ubuntu.com/ubuntu` is the backup for each. The Azure mirror
publishes both the archive and security suites. Custom mirrors, suites,
components, and signing keys are preserved. APT retains package indexes and
signature verification but skips
translations, desktop AppStream/icon indexes, and command-not-found indexes.
The persistent APT settings also apply to later LDAP package installation.
No configuration is required to enable failover. These are the defaults;
optionally override the ordered lists in your Terraform var-file:

```hcl
bastion_apt_archive_mirrors = [
  "https://archive.ubuntu.com/ubuntu",
  "https://azure.archive.ubuntu.com/ubuntu",
]
bastion_apt_security_mirrors = [
  "https://security.ubuntu.com/ubuntu",
  "https://azure.archive.ubuntu.com/ubuntu",
]
```

APT's native `mirror+file:` transport retries failed file downloads in list
order, using distinct `priority:1`, `priority:2`, etc. This applies before the
first metadata refresh and persists for later package operations. Mirror lists
are written under `/etc/apt/mirrors/`; stock Ubuntu archive/security source URLs
are redirected independently without changing suites, components or signing
keys. Custom and third-party sources are untouched. A third-party repository
failure cannot rotate Ubuntu mirrors. An explicit empty list disables that
list's failover and retains the prior stock HTTPS normalization. A one-entry
list has no backup. Explicit operator lists are never extended or reordered.

These are shared system-wide Ubuntu repository settings, not per-package
settings. There are no added network probes, sleeps, or APT refreshes. A working
preferred mirror is used directly; backup requests happen only after a download
failure, including when metadata succeeded but a later package download fails.
Existing APT retry/timeout settings are unchanged. Only explicit empty lists
for both roles retain the prior bootstrap preparation order; otherwise sources
are configured before the first APT operation so it is covered too.

Use only trusted mirrors reachable from the bastion that publish the image's
release and architecture. The included backup is not an availability guarantee.
For AWS alternatives, supply the appropriate existing regional
mirror URL explicitly; no region or DNS endpoint is guessed. An archive mirror
is **not** assumed to publish `<codename>-security`. Prefer HTTPS where the
mirror supports it; HTTP still requires Ubuntu's signed metadata. TLS and
signature checks are never disabled. APT stops if no mirror can supply the
required authenticated metadata/packages. This does not bypass a global outage
or redirect Docker, Kubernetes or Caddy repositories.

Existing bastions retain their original user data; replacing
only `null_resource.bastion_ready` repeats the check, not the failed bootstrap.
Setting these variables does not repair an existing failed instance, replay
user data, or remove lifecycle/termination protection. HTTPS repository access
requires trusted CA certificates on the image; no insecure certificate-bootstrap
fallback is introduced.
The normal bootstrap refreshes metadata once after registering repositories;
an additional refresh is needed only if repository prerequisites are missing.
Podman and its runtime helpers remain installed, including `passt` (which
provides `pasta` for Podman 5 rootless networking). Bootstrap checks both
`podman --version` and `pasta --version` before continuing. Download speed depends on the
host's network; no fixed bootstrap duration is guaranteed. These changes do not
replay bootstrap or replace existing bastions.

### Operator IP for SSH/HTTPS

When `bastion_include_current_ip = true`, your public IP is added to the bastion security group. If corporate firewalls block lookup endpoints, set `bastion_operator_public_ip` manually.

### Bootstrap logs

```bash
cloud-init status
sudo tail -f /var/log/csk-bastion-userdata.log
```

### Caddy

Main config imports site files from `/etc/caddy/Caddyfile.d/*.caddyfile` — add per-service configs there after deploy.

<details>
<summary><strong>IMDSv2 hardening</strong> (optional)</summary>

Set `bastion_require_imdsv2 = true` to require token-based metadata access (mitigates SSRF credential theft).

| Scenario | `bastion_imds_hop_limit = 1` | Fix |
|---|---|---|
| Host-level AWS CLI / SSM | Works | — |
| Containers needing instance IAM role via metadata | Usually fails | Set `bastion_imds_hop_limit = 2` |

Changing IMDS settings **replaces** the bastion on next apply.

</details>

---

## IAM resources

When `create_iam_user = true` and `create_iam_policies = true`:

| Resource | Name |
|---|---|
| IAM user | `<prefix>-csk-ccf-awc-restricted` |
| Credentials | `<prefix>-iam-credentials.csv` (gitignored) |
| Policies | EC2/ELB, Glue, IAM (`<prefix>-*` roles + `ccf-restricted-<prefix>-*` policy attach), Route 53, S3 — five guardrail policies |

Workload role creation requires the protected `iam_workload_boundary_arn`.
Installer-created prefix roles that carry it can receive inline/approved
policies; prefix `*-controlplane` and `*-worker` roles can also be deleted,
tagged and passed to EC2. Other edits/deletes and PassRole require exact,
existing, boundary-protected `iam_approved_role_arns`. Custom prefix policies
remain editable; the user cannot modify its five guardrails or boundary. Only
`AmazonSSMManagedInstanceCore` is AWS-managed attachable. See the
[two-stage migration](security-hardening.md); installers must supply the
boundary.

> **Critical:** The IAM user can only manage resources whose names start with `<prefix>-`. Downstream CSK, CCF, and AWC installers **must use the same prefix** or you will see `AccessDenied` on `iam:CreateRole`, `ec2:RunInstances`, etc.

When zones are not created here, set `existing_public_hosted_zone_id` and `existing_private_hosted_zone_id` for the Route 53 policy scope.

The restricted user's Route 53 policy and the enabled bastion SSM role both allow
`ListHostedZones`, `ListHostedZonesByName`, and `ListHostedZonesByVPC`. These explicit
read-only discovery actions use `Resource = "*"` because the APIs do not support
hosted-zone resource scoping. Record reads/writes retain their existing configured
zone scope; this does not grant new DNS mutation or VPC-association permissions.
`ListHostedZonesByVPC` supports diagnosing a private zone masking a working public
record. Existing stacks require a reviewed Terraform plan/apply with the intended
provisioning identity to update IAM; pulling this code does not change live grants.
Resolve unexpected infrastructure changes before applying. The read grant itself
does not repair missing private DNS records or prove workload recovery.

The IAM model lives in `modules/identity`: its restricted installer-user Route53
policy includes zone-scoped record operations and separate read-only
`route53:GetChange` on `arn:aws:route53:::change/*`. GetChange cannot use hosted-zone
ARNs; listing VPC shadow zones and waiting for `INSYNC` are not record writes.
The Terraform-managed bastion SSM policy grants the same reconciliation reads
when configured zones are present. Both policies also grant
`route53:ListTagsForResource` on the configured hosted zones for CCF DNS
operations; they do not grant tag changes or access to other zones.
Its existing CREATE/UPSERT grant remains;
a separate zone-scoped statement permits **DELETE of AAAA only**, for unusable
IPv6 aliases on verified IPv4 NLBs, not A/CNAME deletion or foreign zones.
The E2E helper submits writes and stale-AAAA deletions separately because Route53
IAM action/type conditions apply to the whole change batch.
Both fresh installs and reruns receive these grants through Terraform; existing
IAM still requires a reviewed plan/apply with the provisioning identity. Kubernetes
trust-manager permissions and external AI-provider credentials are not AWS
Route53 grants and are not fabricated by this policy.

---

## Hosted CCF cloud credentials

Hosted/managed CCF is an **alternative onboarding path** for registering AWS credentials directly with hosted CCF. It is independent of the normal **CSK → self-managed CCF → AWC** flow and is explicitly disabled by default:

```hcl
enable_hosted_ccf_registration = true
hosted_ccf_url                 = "https://ccf.example.com"
hosted_ccf_domain              = "my-organization"
hosted_ccf_robot_access_key    = var.robot_access_key
hosted_ccf_robot_secret_key    = var.robot_secret_key
hosted_ccf_credential_name     = "csk01-aws"
hosted_ccf_aws_account_id      = "123456789012"
hosted_ccf_transport_mode      = "manual"
```

Inject both `hosted_ccf_aws_access_key_id` and `hosted_ccf_aws_secret_access_key` through `TF_VAR_*` or an approved secret manager. Manual mode validates the complete handoff and performs no request.

`terraform output hosted_ccf_handoff` returns only the CCF URL/domain, credential name, provider, AWS account/region, and transport mode for an operator-driven handoff. It never contains robot or AWS key material.

No authoritative public hosted CCF credential endpoint, robot authentication scheme, or AWS payload schema is available. Therefore the module does **not** guess one or include an HTTP client. `external` mode can invoke an approved executable that implements a verified contract. See [`modules/hosted_ccf_registration`](../modules/hosted_ccf_registration/README.md).

Robot and AWS keys are sensitive, excluded from outputs and `<prefix>-csk-prereqs.json`, and never placed in transport command arguments or files by this module. Terraform `sensitive` redacts CLI display but does **not** prevent values from entering state on the Terraform versions supported here. Protect remote state with encryption and strict ACLs, inject secrets with `TF_VAR_*` or an approved secret manager, and rotate credentials after use.

---

## Route 53 hosted zones

| Zone | Flag | DNS name |
|---|---|---|
| Public | `create_public_hosted_zone` | `<prefix>.<parent_hosted_zone>` |
| Private | `create_private_hosted_zone` | Same name, VPC-internal resolution |

### Parent delegation

| Parent zone location | Configuration |
|---|---|
| Same AWS account | `create_parent_ns_delegation = true` (default) — automatic NS records |
| Different account, manual | `create_parent_ns_delegation = false` → use `terraform output route53_public_zone_name_servers` |
| Different account, automated | `create_parent_ns_delegation = true` + `parent_hosted_zone_role_arn` |

Private zones do not need parent delegation — only the public zone needs NS records in the parent domain.

---

## CSK prerequisites JSON

Default: **on** (`write_csk_prereqs_json = true`).

| | |
|---|---|
| File | `<prefix>-csk-prereqs.json` (mode `0600`, gitignored) |
| Output | `terraform output csk_prereqs_json_file` |
| Contains | VPC, subnets, SG, EFS, S3, IAM, Route 53, ACM, bastion — structured for downstream installers |

```json
{
  "prefix": "csk01",
  "aws_region": "us-east-1",
  "vpc": { "id": "vpc-...", "cidr": "10.0.0.0/16" },
  "private_subnets": [{ "id": "subnet-...", "name": "csk01-csk-private-01", "az": "us-east-1a" }],
  "bastion": { "instance_id": "i-...", "ice_connect_command": "aws ec2-instance-connect ssh ...", "ssm_connect_command": "aws ssm start-session ..." }
}
```

---

## Cost estimate report

**Preferred:** [offline v1 reporting](cost-report.md) adds TXT/JSON/CSV
inventory, provider-priced charge lines, reconciled rollups and separate recorded
billed costs without cloud calls. Unknown usage/prices/specs remain explicit.

Default: **on** (`write_cost_report = true`). Writes `<prefix>-cost-report.txt` with hourly/daily/weekly/monthly estimates for NAT, bastion, EFS, S3, and Route 53 resources **this module** creates.

```bash
cat $(terraform output -raw cost_report_file)
```

- Dynamic pricing (`cost_use_dynamic_pricing = true`, default): AWS Price List API for `aws_region` — requires AWS CLI + jq at plan/apply.
- Does **not** include CSK/CCF worker nodes, load balancers, or downstream resources — use AWS Cost Explorer for actual bills.

Tune assumptions: `cost_assumed_nat_data_gb_month`, `cost_assumed_efs_storage_gb`, `cost_assumed_s3_storage_gb`.

---

## Existing VPC mode

Set `create_vpc = false` and provide `existing_vpc_id` to add CSK/CCF prerequisites into a shared VPC.

**Checklist before apply**

1. VPC is in the same region as `aws_region`
2. DNS support + DNS hostnames enabled on the VPC
3. Subnet CIDRs fit inside the VPC CIDR and do not overlap existing subnets — **set explicit `private_subnets` / `public_subnets`**
4. If the VPC already has an IGW → set `create_public_subnet = false`
5. Run `terraform plan` — confirm no new VPC is created

| | New VPC | Existing VPC |
|---|---|---|
| VPC | Created | Data lookup only |
| Subnets, SG, NAT, bastion, EFS, S3, IAM, DNS | Same | Same |
| Auto subnet CIDRs | From `vpc_cidr` | From existing VPC CIDR — **overlap risk** |
| IGW | Created when public tier on | **Fails** if VPC already has one |

<details>
<summary><strong>Common failure modes</strong></summary>

| Symptom | Cause | Fix |
|---|---|---|
| `InvalidSubnet.Range` | CIDR overlap | Explicit subnet CIDRs in free space |
| `already has an internet gateway` | IGW exists | `create_public_subnet = false` |
| Private zone not resolving | DNS disabled on VPC | Enable in AWS console |
| `existing_vpc_id must be set` | Missing VPC ID | Set `existing_vpc_id` |

</details>

---

## Variable rules

Invalid flag combinations fail at **`terraform plan`** with an explicit error. Quick reference:

```
create_vpc=false              → existing_vpc_id required
create_bastion=true           → create_public_subnet=true
bastion_ssm_only=true         → bastion_enable_ssm=true
create_acm_certificate=true   → create_public_hosted_zone=true
create_s3_bucket=true         → s3_bucket_name non-empty
create_iam_policies=true      → create_iam_user=true
enable_hosted_ccf_registration=true → CCF/robot/credential/AWS fields required
hosted_ccf_transport_mode=external → absolute approved transport executable required
create_parent_ns_delegation   → create_public_hosted_zone=true
parent_hosted_zone_role_arn   → create_public_hosted_zone + create_parent_ns_delegation
cost_use_dynamic_pricing=true → AWS CLI + jq at plan/apply
```

<details>
<summary><strong>Full dependency tables</strong> (VPC, bastion, S3, IAM, Route 53, EFS, exports)</summary>

### VPC

| When | Then |
|---|---|
| `create_vpc = false` | `existing_vpc_id` required; `vpc_cidr` ignored |
| `create_vpc = true` | `existing_vpc_id` must be empty |

### Bastion

| When | Then |
|---|---|
| `create_bastion = true` | `create_public_subnet = true` required |
| `bastion_ssm_only = true` | `bastion_enable_ssm = true`; no SSH key or ingress |
| `bastion_ssh_allowed_cidrs = []` | Rejected in SSH mode; SSM-only creates no inbound rules |

### S3 / IAM / Route 53 / exports

| When | Then |
|---|---|
| `create_s3_bucket = true` | `s3_bucket_name` non-empty → bucket `<prefix>-<s3_bucket_name>` |
| `s3_bucket_advanced_features = true` | S3 bucket must exist |
| `create_iam_policies = true` | `create_iam_user = true` |
| `enable_hosted_ccf_registration = true` | Complete hosted CCF and AWS credential handoff required |
| `hosted_ccf_transport_mode = "external"` | Absolute approved transport executable required |
| `create_parent_ns_delegation = true` | `create_public_hosted_zone = true` |
| `create_acm_certificate = true` | `create_public_hosted_zone = true` |
| `write_csk_prereqs_json = true` | Writes local JSON; sets output path |
| `write_cost_report = true` | Writes local txt; sets output path |

</details>

---

## Input variables

Only **`prefix`** and **`aws_region`** lack defaults in `variables.tf`. The sample overrides several module defaults; review the [conditional input checklist](README-full-reference.md#terraform-input-checklist) before using it.

| Group | Key variables | Default highlights |
|---|---|---|
| **VPC** | `create_vpc`, `existing_vpc_id`, `vpc_cidr` | New VPC `10.0.0.0/16` |
| **Subnets** | `private_subnets`, `create_public_subnet`, `public_subnets` | One private subnet in the first available AZ |
| **Bastion** | `create_bastion`, `bastion_enable_ssm`, `bastion_ssm_only`, `bastion_ssh_allowed_cidrs` | SSM on; bastion off by default |
| **Storage** | `create_efs`, `create_s3_bucket`, `s3_bucket_name`, `s3_bucket_advanced_features` | Off by default |
| **IAM** | `create_iam_user`, `create_iam_policies`, `iam_additional_name_patterns` | Off by default |
| **Hosted CCF** | `enable_hosted_ccf_registration`, `hosted_ccf_*` | Off; manual transport |
| **DNS** | `parent_hosted_zone`, `create_public_hosted_zone`, `create_private_hosted_zone`, `create_parent_ns_delegation`, `create_acm_certificate` | Zones on; ACM off |
| **Exports** | `write_csk_prereqs_json`, `write_cost_report`, `cost_use_dynamic_pricing` | Both exports on |
| **Tags** | `owner`, `tags` | Merged into all resources |

<details>
<summary><strong>Complete variable list</strong> (all names, types, defaults)</summary>

### Required

| Variable | Type | Description |
|---|---|---|
| `prefix` | `string` | Deployment prefix (4–10 chars); must match downstream installers |
| `aws_region` | `string` | AWS region |

### General

| Variable | Default | Description |
|---|---|---|
| `owner` | `coe-pse-apac` | Owner tag |
| `tags` | `{}` | Additional common tags |

### VPC & networking

| Variable | Default | Description |
|---|---|---|
| `create_vpc` | `true` | Create VPC vs use `existing_vpc_id` |
| `existing_vpc_id` | `""` | Required when `create_vpc = false` |
| `vpc_cidr` | `10.0.0.0/16` | New VPC CIDR only |
| `vpc_name` | `<prefix>-csk-vpc` | New VPC name |
| `private_subnets` | auto `/24` | List of `{ name, cidr, az, tags }` |
| `create_public_subnet` | `false` | Public tier + NAT |
| `public_subnets` | auto `/24` | Public subnet definitions |

### Bastion

| Variable | Default | Description |
|---|---|---|
| `create_bastion` | `false` | Launch jump host (requires public subnet) |
| `bastion_instance_type` | `t3.medium` | EC2 type |
| `bastion_use_eip` | `true` | Associate a dedicated Elastic IP with the bastion |
| `bastion_enable_ssm` | `true` | Session Manager |
| `bastion_ssm_only` | `false` | No SSH ingress |
| `bastion_ssh_allowed_cidrs` | `[]` | Trusted IPv4/IPv6 sources; empty rejected in SSH mode |
| `bastion_enable_http` | `false` | Optional TCP 80 from trusted CIDRs; ignored in SSM-only mode |
| `bastion_http01_enabled` | `false` | Public IPv4 TCP 80 for bastion HTTP-01; requires a created, non-SSM-only bastion |
| `bastion_include_current_ip` | `true` | Auto-add operator IP |
| `bastion_operator_public_ip` | `""` | Manual IP when lookup blocked |
| `bastion_require_imdsv2` | `false` | Require IMDSv2 |
| `bastion_imds_hop_limit` | `1` | Metadata hop limit |
| `bastion_install_ccf_dns_scripts` | `true` | Install the CCF DNS toolkit on a created bastion |
| `bastion_ccf_dns_install_user` | `auto` | Toolkit owner/home: `auto`, `root`, `ec2-user`, or `ubuntu` |

With both HTTP settings `false`, the bastion has no TCP 80 ingress.
`bastion_enable_http` allows trusted CIDRs; `bastion_http01_enabled` separately
allows public IPv4. Neither changes application ingress. Public bastion HTTP-01
does not install or configure an ACME responder. Review [security and migration guidance](security-hardening.md)
before enabling it or upgrading an existing deployment.

For Make-based deployments, `terraform-inputs.yaml.sample` is an alternative
to tfvars. Copy it to `terraform-inputs.<PREFIX>.yaml`, edit it, and run:

```bash
make plan PREFIX=<PREFIX> YAML_CONFIG=terraform-inputs.<PREFIX>.yaml PLAN_FILE=<PREFIX>.plan
terraform show <PREFIX>.plan
make apply PREFIX=<PREFIX> PLAN_FILE=<PREFIX>.plan
```

YAML plans require a new saved-plan filename; apply uses that exact reviewed
plan, not the YAML again. Before any saved-plan apply, the wrapper verifies
that the plan's prefix matches `PREFIX`. YAML planning rejects `terraform.tfvars`,
`terraform.tfvars.json`, and `*.auto.tfvars[.json]` in the Terraform root:
move them elsewhere first to prevent unintended input inheritance. Terraform
environment variables and CLI arguments can still affect inputs; review them
and the saved plan. Treat the YAML and plan as sensitive files. YAML is
supported only for Make plan/apply, not direct `terraform -var-file`, destroy,
or configuration-onboarding commands. It uses Terraform's `yamldecode` subset;
Python 3 and Terraform are required.

### S3, IAM, EFS, Route 53, exports

| Variable | Default | Description |
|---|---|---|
| `create_s3_bucket` | `false` | Artifact bucket |
| `s3_bucket_name` | `""` | Suffix → `<prefix>-<s3_bucket_name>` |
| `s3_bucket_advanced_features` | `false` | Versioning, SSE, lifecycle |
| `create_iam_user` | `false` | Restricted deployer user |
| `create_iam_policies` | `false` | Four scoped policies |
| `enable_hosted_ccf_registration` | `false` | Validate/register an AWS credential with hosted CCF |
| `hosted_ccf_transport_mode` | `manual` | Safe handoff; `external` invokes an approved transport |
| `create_efs` | `false` | Shared NFS storage |
| `parent_hosted_zone` | `clouderapartners.click` | Parent domain |
| `create_public_hosted_zone` | `true` | Public child zone |
| `create_private_hosted_zone` | `true` | Private VPC zone |
| `create_parent_ns_delegation` | `true` | Auto NS in parent |
| `parent_hosted_zone_role_arn` | `""` | Cross-account delegation role |
| `create_acm_certificate` | `false` | Wildcard ACM cert |
| `existing_public_hosted_zone_id` | placeholder | IAM policy scope when zone not created |
| `existing_private_hosted_zone_id` | placeholder | IAM policy scope when zone not created |
| `write_csk_prereqs_json` | `true` | Local JSON export |
| `write_cost_report` | `true` | Local cost report |
| `cost_use_dynamic_pricing` | `true` | AWS Price List API lookup |
| `cost_assumed_nat_data_gb_month` | `100` | NAT data assumption |
| `cost_assumed_efs_storage_gb` | `50` | EFS storage assumption |
| `cost_assumed_s3_storage_gb` | `100` | S3 storage assumption |

</details>

---

## Developer tooling

**Makefile** (auto-selects/creates workspace `<PREFIX>` when `PREFIX` is set):

```bash
make init-config PREFIX=<name>   # create terraform.tfvars.<name> + workspace
make show-config PREFIX=<name> # pre-flight checklist
make plan PREFIX=<name>
make apply PREFIX=<name>
make show-outputs PREFIX=<name>
make ssm-bastion PREFIX=<name>
make ice-bastion PREFIX=<name>
make ssh-bastion PREFIX=<name>
make destroy PREFIX=<name>
make list-prefixes             # saved tfvars + workspaces
make help / make help-more
```

For orphaned AWS resources when normal teardown is unavailable, see
[emergency prefix cleanup](cleanup-prefix.md). The script previews by default
and requires explicit confirmation before permanently deleting resources and data.

**Direct Terraform** (per-prefix workspace — same isolation as Make):

```bash
terraform init
terraform workspace list
terraform workspace new <name>      # first deployment for this prefix
# terraform workspace select <name> # switch to an existing prefix workspace
terraform plan  -var-file=terraform.tfvars.<name>
terraform apply -var-file=terraform.tfvars.<name>
terraform output -raw vpc_id
terraform output -json
terraform destroy -var-file=terraform.tfvars.<name>
```

With an existing bastion, both destroy commands above stop at its unconditional
destruction guard. Full teardown needs separately reviewed maintenance and
verified off-host backups; disabling prompts cannot remove this protection.

**Hygiene:** `make fmt`, `make validate`, `make docs`

**Pre-commit:** `pre-commit install && pre-commit run --all-files` — fmt, validate, terraform-docs, shellcheck.

**CI:** GitHub Actions on push/PR — fmt check, validate, shellcheck.

**Remote state:** See the [backend checklist](README-full-reference.md#optional-backend-checklist) before copying/editing `backend.tf.example`. Use normal init for a new backend; `terraform init -migrate-state` is an intentional existing-state migration, not a preflight check.

---

## Optional helper scripts (`scripts/`)

Manual DNS/Route 53 helpers — **not** invoked by Terraform. The self-contained
[CCF DNS toolkit](../scripts/ccf-dns/README.md) uses validated flags, dry runs,
explicit write confirmation, standard AWS credential resolution, and guarded
Caddy reloads. Do not use scripts and Terraform to manage the same zones or
records.

When a bastion is created, Terraform includes this toolkit in its compressed
cloud-init payload by default and installs it at `~/ccf-dns` for the selected
account. Set `bastion_install_ccf_dns_scripts = false` to omit it, or set
`bastion_ccf_dns_install_user` to `root`, `ec2-user`, or `ubuntu` for a custom
AMI. The installer skips delivery without failing cloud-init if that account
does not exist. Existing instances do not rerun user data after script changes;
replace the bastion instance or manually sync `scripts/ccf-dns`.

| Script | Purpose |
|---|---|
| `ccf-dns/create-hosted-zones.sh` | Safely create/reuse zones and parent NS delegation |
| `ccf-dns/sync-public-records.sh` | Public A records + validated bastion Caddy reload |
| `ccf-dns/sync-private-records.sh` | Private CCF ALIAS records to the internal NLB |
| `ccf-dns/sync-awc-core.sh` | AWC console/knox/registry public DNS and Caddy workflow |
| `ccf-dns/sync-awc-data-services.sh` | AWC Data Services 10-group/29-host workflow |

Prefer Terraform variables (`create_public_hosted_zone`, etc.) for new deployments.

---

## Provider requirements

| Provider | Version |
|---|---|
| `hashicorp/aws` | `>= 5.0.0` |
| `hashicorp/tls` | `>= 4.0` |
| `hashicorp/local` | `>= 2.4` |
| `hashicorp/null` | `>= 3.0` |
| `hashicorp/external` | `>= 2.3` |

Terraform `>= 1.3` or OpenTofu `>= 1.6`. Provider versions pinned in `.terraform.lock.hcl`.

---

## Authors

- **Kuldeep Sahu** — [ksahu@cloudera.com](mailto:ksahu@cloudera.com)

---

## License

Copyright 2025 Cloudera, Inc. Licensed under the [Apache License, Version 2.0](https://www.apache.org/licenses/LICENSE-2.0).

# AWS CSK & CCF prerequisites

🚀 Provision AWS networking and optional bastion, storage, IAM and DNS for Cloudera installers. **Choose either Make or Terraform** below.

## 🧭 Before you start

- Use Terraform 1.3+, AWS CLI v2 and an independent provisioning identity. Make wrappers also need Bash 4.4+ and Make; YAML needs Python 3. The optional S3 backend lockfile needs Terraform 1.10+.
- Choose your own deployment prefix: 4–10 lowercase letters/digits, starting with a letter. `awcdev` below is an example, not an account or credential. Keep the same prefix across this deployment's CSK, CCF and AWC resources.
- If clouds share a parent DNS domain, use distinct per-cloud prefixes or coordinate ownership of shared DNS names and delegation.
- Configure any remote backend **before initialization**. Existing deployments must retain their original backend, state, workspace, prefix and provisioning identity. Protect state, plans, keys, credentials and exports; workspaces are not an AWS permission boundary.
- Review the [configuration checklist](docs/README-full-reference.md#pre-run-configuration-checklist) and [security guidance](docs/security-hardening.md). Samples contain placeholders and enable chargeable resources; do not deploy unchanged.

## 🔑 Authenticate

For IAM Identity Center, get the start URL or issuer URL, SSO region, target account and provisioning role from your administrator:

```bash
aws configure sso --profile csk-provisioner  # once
aws sso login --profile csk-provisioner
export AWS_PROFILE=csk-provisioner
aws sts get-caller-identity
aws configure get region --profile "$AWS_PROFILE"
```

Confirm the account and role. Terraform uses the profile in the same shell; explicit credential environment variables or provider configuration can override it, and backend credentials can differ. For other credential providers, follow your organization's login procedure and verify with `aws sts get-caller-identity`. Never commit credentials.

## Configure

Replace `awcdev` consistently. Edit the region, domain, connectivity and optional resources; for a bastion, prefer SSM-only. SSH requires approved nonempty CIDRs and rejects `/0`. Dynamic pricing defaults on and requires AWS CLI and `jq`; set `cost_use_dynamic_pricing = false` to avoid live lookup.

| Make | Direct Terraform |
|---|---|
| `make init-config PREFIX=awcdev` | `cp -n terraform.tfvars.sample terraform.tfvars.awcdev` |
| `vi terraform.tfvars.awcdev` | `vi terraform.tfvars.awcdev` |
| `make show-config PREFIX=awcdev` | `terraform init` |
| Workspace created/selected by Make | `terraform workspace new awcdev` (first time) **or** `terraform workspace select awcdev` (existing) |

Set `prefix = "awcdev"` in tfvars. `make init-config` initializes the backend and selects/creates a workspace named after the prefix; it does not provision infrastructure. Direct Terraform has no equivalent to the Make configuration checklist: review the linked checklist manually. Both flows can inherit Terraform environment variables and automatically loaded tfvars; review them before planning.

## ▶️ Plan and apply

Use the **same backend and workspace** for plan, apply and outputs. Run `umask 077` before planning to protect the saved plan, then review it with `terraform show -no-color awcdev.plan`.

| Step | Make | Direct Terraform |
|---|---|---|
| Check format | `make fmt-check` | `terraform fmt -check -recursive` |
| Validate | `make validate PREFIX=awcdev` | `terraform validate` |
| Plan | `make plan PREFIX=awcdev PLAN_FILE=awcdev.plan` | `terraform plan -var-file=terraform.tfvars.awcdev -out=awcdev.plan` |
| Apply reviewed plan | `make apply PREFIX=awcdev PLAN_FILE=awcdev.plan` | `terraform apply awcdev.plan` |

**Stop before apply:** verify account, region, workspace, inputs, IAM, costs and replacements. For an existing bastion, follow the [saved-plan safety gate](docs/provisioning-runbook.md#2-initialize-plan-approve-apply); do not approve bastion or supporting-resource destruction or replacement. Make checks that a saved plan's prefix matches `PREFIX`, but this is not proof of workspace provenance; direct Terraform does not check the prefix. Verify both prefix and originating workspace before applying. `make apply` **without** `PLAN_FILE` creates a new plan instead of applying the reviewed one; review its displayed changes before approval.

### 📝 YAML alternative

Make can plan from the [YAML sample](terraform-inputs.yaml.sample). Set `prefix: "awcdev"` and replace every placeholder. For SSM-only, set `bastion_enable_ssm: true`, `bastion_ssm_only: true` and `bastion_ssh_allowed_cidrs: []`.

```bash
cp -n terraform-inputs.yaml.sample terraform-inputs.awcdev.yaml
chmod 600 terraform-inputs.awcdev.yaml
vi terraform-inputs.awcdev.yaml
umask 077
make plan PREFIX=awcdev YAML_CONFIG=terraform-inputs.awcdev.yaml PLAN_FILE=awcdev.plan
terraform show -no-color awcdev.plan
```

Use a **new** plan filename. After review, apply with either saved-plan command in the table; omit `YAML_CONFIG` on apply. YAML planning rejects root `terraform.tfvars`, `terraform.tfvars.json` and `*.auto.tfvars[.json]`; move them elsewhere first. Environment variables can still supply inputs. YAML keys must be Terraform variables and its prefix must match `PREFIX`. Terraform cannot consume this YAML directly, and Make destroy does not accept it. See [YAML restrictions](docs/provisioning-runbook.md#2-initialize-plan-approve-apply).

## 📦 Verify and hand off

| Task | Make | Direct Terraform |
|---|---|---|
| View outputs | `make show-outputs PREFIX=awcdev` | `terraform output` |
| Connect to an SSM-enabled bastion | `make ssm-bastion PREFIX=awcdev` | `terraform output -raw bastion_ssm_connect_command` (print, then run) |

Make output and bastion helpers require `terraform.tfvars.awcdev`, even after a YAML-only plan; use direct Terraform in the selected workspace if that file is absent. SSM also requires the Session Manager plugin and appropriate permissions. Securely hand off the generated prerequisites JSON when enabled. Check cloud-init and resources with the [verification checklist](docs/provisioning-runbook.md#3-validate-and-hand-off). The legacy cost report is an incomplete estimate, not billed costs; see [cost reporting](docs/cost-report.md).

## 📚 More

[Detailed operator reference](docs/aws-operator-reference.md) · [Full reference](docs/README-full-reference.md) · [Provisioning and teardown](docs/provisioning-runbook.md) · [Manual AWS creation](docs/manual-creation.md) · [DNS toolkit](scripts/ccf-dns/README.md) · [Grafana](dashboards/grafana/README.md) · [Changelog](CHANGELOG.md)

⚠️ Normal destroy is blocked by the bastion destruction guard. Review the [teardown guidance](docs/provisioning-runbook.md) and verified off-host backups; never bypass lifecycle protection. For orphaned resources, see [emergency cleanup](docs/cleanup-prefix.md).

Cloudera's version-specific documentation is authoritative: [AWC AWS requirements](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/ccf-aws-aws-requirements.html) · [CCF AWS requirements](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-aws-aws-requirements.html). Licensed under [Apache 2.0](https://www.apache.org/licenses/LICENSE-2.0).

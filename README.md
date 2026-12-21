# AWS prerequisites for CSK & CCF

🚀 Build AWS networking and optional bastion, storage, IAM and DNS for Cloudera Service for Kubernetes (CSK), Cloudera Cloud Factory (CCF) and Cloudera Anywhere Cloud (AWC) installers.

**Start here:** [Before you begin](#before-you-begin) · [Sign in](#authenticate) · [Configure](#configure) · [Deploy](#plan-review-apply) · [Cloudera docs](#official-cloudera-references)

**[Configuration checklist](docs/README-full-reference.md#pre-run-configuration-checklist)** · **[Detailed reference](docs/aws-operator-reference.md)** · **[Provisioning & teardown](docs/provisioning-runbook.md)** · **[Security guidance](docs/security-hardening.md)**

<a id="before-you-begin"></a>

## 🧭 Before you begin

| Requirement | Check |
|---|---|
| Tools | Terraform 1.3+, AWS CLI v2; Make wrappers need Bash 4.4+ and Make; YAML needs Python 3. S3 backend lockfiles need Terraform 1.10+. |
| Identity | An independent AWS provisioning identity with permissions for your selected resources. |
| Prefix | Choose 4–10 lowercase letters/digits, starting with a letter. `awcdev` is an example deployment identifier, not an account or credential. Keep your own prefix consistent across this deployment's CSK, CCF and AWC resources. |
| DNS | When clouds share a parent domain, use distinct per-cloud prefixes or coordinate ownership of shared names and delegation. |
| State | Configure any remote backend **before initialization**. Existing deployments must retain their original backend, state, workspace, prefix and provisioning identity. |

> [!IMPORTANT]
> Samples enable chargeable resources and contain placeholders. Review inputs before deploying. Protect state, plans, credentials, keys and exports; workspaces are not an AWS permission boundary.

<a id="authenticate"></a>

## 🔐 Authenticate

For IAM Identity Center, get the start URL or issuer URL, SSO region, target account and provisioning role from your administrator:

```bash
aws configure sso --profile csk-provisioner  # once
aws sso login --profile csk-provisioner
export AWS_PROFILE=csk-provisioner
aws sts get-caller-identity
aws configure get region --profile "$AWS_PROFILE"
```

Confirm the account and role. Terraform uses the profile in the same shell; explicit credential environment variables or provider configuration can override it, and backend credentials can differ. For other credential providers, follow your organization's login procedure and verify with `aws sts get-caller-identity`. Never commit credentials.

<a id="configure"></a>

## 📝 Configure

Choose **one** path. Replace `awcdev` consistently; in tfvars, set `prefix = "awcdev"`, region, domain, connectivity and optional resources.

### Option A · Make

```bash
make init-config PREFIX=awcdev
vi terraform.tfvars.awcdev
make show-config PREFIX=awcdev
```

Make copies the sample, initializes Terraform and creates/selects a workspace named after the prefix; it does not provision infrastructure.

### Option B · Terraform

```bash
cp -n terraform.tfvars.sample terraform.tfvars.awcdev
vi terraform.tfvars.awcdev
terraform init
terraform workspace new awcdev       # first deployment only
# terraform workspace select awcdev  # instead, for an existing workspace
```

Direct Terraform has no equivalent to `make show-config`; review the [checklist](docs/README-full-reference.md#pre-run-configuration-checklist) manually. Both paths can inherit environment variables and automatically loaded tfvars.

> [!NOTE]
> Prefer SSM-only bastion access. SSH requires approved nonempty CIDRs and rejects `/0`. Dynamic pricing defaults on and requires AWS CLI and `jq`; set `cost_use_dynamic_pricing = false` to avoid live lookup.

<a id="plan-review-apply"></a>

## 🚀 Plan, review, apply

Use the **same backend and workspace** throughout. Run `umask 077` before planning to protect the saved plan.

| Step | Make | Direct Terraform |
|---|---|---|
| Format check | `make fmt-check` | `terraform fmt -check -recursive` |
| Validate | `make validate PREFIX=awcdev` | `terraform validate` |
| Save plan | `make plan PREFIX=awcdev PLAN_FILE=awcdev.plan` | `terraform plan -var-file=terraform.tfvars.awcdev -out=awcdev.plan` |
| Review | `terraform show -no-color awcdev.plan` | `terraform show -no-color awcdev.plan` |

> [!CAUTION]
> **Stop before apply:** verify account, region, inputs, IAM, costs, replacements, prefix and originating workspace. Make checks the plan prefix, not its workspace provenance; direct Terraform does not check the prefix. `make apply` without `PLAN_FILE` creates a **new plan**; review it before approval. For existing bastions, follow the [saved-plan safety gate](docs/provisioning-runbook.md#2-initialize-plan-approve-apply); do not approve bastion or supporting-resource destruction or replacement.

| Apply the reviewed plan with Make | Or with Terraform |
|---|---|
| `make apply PREFIX=awcdev PLAN_FILE=awcdev.plan` | `terraform apply awcdev.plan` |

<a id="yaml-alternative"></a>

## 📄 YAML alternative

Make can plan from the [YAML sample](terraform-inputs.yaml.sample). Terraform cannot consume this YAML directly, and Make destroy does not accept it.

Before planning:

- Set `prefix: "awcdev"` and replace every placeholder. For SSM-only, set `bastion_enable_ssm: true`, `bastion_ssm_only: true` and `bastion_ssh_allowed_cidrs: []`.
- Move root `terraform.tfvars`, `terraform.tfvars.json` and `*.auto.tfvars[.json]` elsewhere. YAML keys must be Terraform variables; the prefix must match `PREFIX`. Environment variables can still supply inputs.
- Use a **new** plan filename. Protect the YAML and plan.

```bash
cp -n terraform-inputs.yaml.sample terraform-inputs.awcdev.yaml
chmod 600 terraform-inputs.awcdev.yaml
vi terraform-inputs.awcdev.yaml
umask 077
make plan PREFIX=awcdev YAML_CONFIG=terraform-inputs.awcdev.yaml PLAN_FILE=awcdev.plan
terraform show -no-color awcdev.plan
```

After review, apply with either saved-plan command above, without passing `YAML_CONFIG`. See the [YAML restrictions](docs/provisioning-runbook.md#2-initialize-plan-approve-apply).

<a id="verify-and-hand-off"></a>

## ✅ Verify and hand off

| Task | Make | Direct Terraform |
|---|---|---|
| View outputs | `make show-outputs PREFIX=awcdev` | `terraform output` |
| Connect to an SSM-enabled bastion | `make ssm-bastion PREFIX=awcdev` | `terraform output -raw bastion_ssm_connect_command` (print, then run) |

Make output and bastion helpers require `terraform.tfvars.awcdev`, even after a YAML-only plan; use direct Terraform in the selected workspace if absent. SSM requires the Session Manager plugin and appropriate permissions.

Securely hand off the generated prerequisites JSON when enabled. Check cloud-init and resources using the [verification checklist](docs/provisioning-runbook.md#3-validate-and-hand-off). The legacy cost report is an incomplete estimate, not billed costs; see [cost reporting](docs/cost-report.md).

> [!WARNING]
> Normal destroy is blocked by the bastion destruction guard. Review the [teardown guidance](docs/provisioning-runbook.md) and verified off-host backups; never bypass lifecycle protection. For orphaned resources, see [emergency cleanup](docs/cleanup-prefix.md).

<a id="official-cloudera-references"></a>

## 🔗 Official Cloudera references

Use documentation for your product and version; this deployer may not cover every requirement.

- **AWC 2.0:** [Infrastructure overview](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/awc-setting-up-infrastructure-overview.html) · [AWS requirements](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/ccf-aws-aws-requirements.html) · [Prepare CCF for AWC](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/awc-preparing-ccf-for-awc.html)
- **CCF 2.0:** [AWS requirements](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-aws-aws-requirements.html) · [Non-air-gapped prerequisites](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-prereq-prerequisites-for-installing-cloudera-cloud-factory.html)
- **CSK:** [Cluster prerequisites for air-gapped CCF 2.0](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-prereq-ag-cloudera-service-for-kubernetes-cluster-for-cloudera-cloud-factory.html)

CCF references alone do not cover all AWC requirements.

<a id="more-resources"></a>

## 📚 More resources

[Manual AWS creation](docs/manual-creation.md) · [DNS toolkit](scripts/ccf-dns/README.md) · [Grafana](dashboards/grafana/README.md) · [Changelog](CHANGELOG.md) · [Full historical reference](docs/README-full-reference.md)

**Maintainer: Kuldeep Sahu** · Licensed under [Apache 2.0](https://www.apache.org/licenses/LICENSE-2.0).

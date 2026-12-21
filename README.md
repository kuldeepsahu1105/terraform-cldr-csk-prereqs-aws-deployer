# AWS CSK & CCF prerequisites

🚀 Terraform provisions AWS networking and optional bastion, storage, IAM and DNS for downstream Cloudera installers.

## 🧭 Before you begin

- Use Terraform **1.3+**, AWS CLI **v2**, Bash **4.4+**, Make, and an independent provisioning identity. The optional S3 backend lockfile requires Terraform **1.10+**.
- Confirm the AWS account and region. Choose a unique **4–10 character lowercase alphanumeric prefix**, starting with a letter, to identify this deployment's CSK, CCF and AWC resources. It is not a credential or account; choose your own and retain it for the deployment.
- If deployments in different clouds share a parent DNS domain, use distinct per-cloud prefixes or coordinate ownership of the shared DNS names and delegation.
- Review the [configuration checklist](docs/README-full-reference.md#pre-run-configuration-checklist) and [security guidance](docs/security-hardening.md). The sample enables chargeable resources and contains placeholders; **do not deploy it unchanged**.
- Configure any remote backend **before** initialization. For an existing deployment, retain its original backend, state, workspace, prefix and provisioning identity.
- Protect Terraform state, saved plans, generated credentials, keys and prerequisite exports. Workspaces isolate state, not AWS permissions.

## 🔑 Authenticate Terraform

For IAM Identity Center (SSO), obtain the start URL or issuer URL, SSO region, target account and provisioning role from your administrator. Configure once, then sign in:

```bash
aws configure sso --profile csk-provisioner
aws sso login --profile csk-provisioner
export AWS_PROFILE=csk-provisioner
aws sts get-caller-identity
aws configure get region --profile "$AWS_PROFILE"
```

Confirm the returned account and role before proceeding; use the configured region for `aws_region` if appropriate. Terraform's AWS provider uses the selected profile's credentials; explicit credential environment variables or provider configuration can take precedence. Clear unintended credential overrides and verify the identity in the same shell that runs Make. The backend may use separate credentials. If your organization uses another AWS credential provider, follow its approved login procedure and verify with `aws sts get-caller-identity` instead. Do not paste credentials into tfvars or commit them.

## Configure

From a checkout of this repository:

```bash
make init-config PREFIX=awcdev
vi terraform.tfvars.awcdev
make show-config PREFIX=awcdev
```

Replace the illustrative `awcdev` throughout with your chosen deployment prefix. `init-config` copies the sample, initializes Terraform and creates or selects a separate workspace named after that prefix; it does not provision infrastructure. Edit the region, domain, networking and optional resources for your environment. For bastion access, prefer SSM-only; SSH mode requires approved nonempty CIDRs and rejects `/0`. Dynamic pricing (enabled by default) needs AWS CLI and `jq`; set `cost_use_dynamic_pricing = false` to avoid live pricing lookup.

### 📝 Alternative: prepare YAML

Instead of tfvars, use the [YAML sample](terraform-inputs.yaml.sample) with Make and Python 3:

```bash
test ! -e terraform-inputs.awcdev.yaml && cp terraform-inputs.yaml.sample terraform-inputs.awcdev.yaml
chmod 600 terraform-inputs.awcdev.yaml
vi terraform-inputs.awcdev.yaml
```

Set `prefix: "awcdev"`, set the region and replace **every** placeholder with approved values. For example, SSM-only access can use:

```yaml
bastion_enable_ssm: true
bastion_ssm_only: true
bastion_ssh_allowed_cidrs: []
```

YAML uses Terraform variable names; the prefix must match `PREFIX`, and unknown keys fail. Before planning, move root `terraform.tfvars`, `terraform.tfvars.json` and `*.auto.tfvars[.json]` files elsewhere: YAML planning rejects them. Environment variables can still supply inputs. Keep the YAML and plan private. See [YAML restrictions](docs/provisioning-runbook.md#2-initialize-plan-approve-apply).

## ▶️ Plan and apply

For tfvars:

```bash
make fmt-check
make validate PREFIX=awcdev
umask 077
make plan PREFIX=awcdev PLAN_FILE=awcdev.plan
terraform show -no-color awcdev.plan
```

For YAML instead, use a **new** plan filename:

```bash
umask 077
make plan PREFIX=awcdev YAML_CONFIG=terraform-inputs.awcdev.yaml PLAN_FILE=awcdev.plan
terraform show -no-color awcdev.plan
```

**Stop and review:** confirm account, region, workspace, resources, IAM scope and costs. For an existing bastion, do not approve instance or supporting-resource destruction or replacement; follow the [saved-plan safety gate](docs/provisioning-runbook.md#2-initialize-plan-approve-apply). Apply only the reviewed plan:

```bash
make apply PREFIX=awcdev PLAN_FILE=awcdev.plan
```

Do not pass `YAML_CONFIG` to apply; YAML is supported for Make planning, not destroy or direct `terraform -var-file`. Run `make help` or `make help-more` for more targets.

## 📦 Verify and hand off

```bash
make show-outputs PREFIX=awcdev
make show-bastion PREFIX=awcdev   # if a bastion was created
make ssm-bastion PREFIX=awcdev    # if SSM is enabled
```

When enabled, securely hand off `<prefix>-csk-prereqs.json` to the downstream installer without editing it. Confirm bastion cloud-init and the deployed resources using the [verification checklist](docs/provisioning-runbook.md#3-validate-and-hand-off). The legacy cost report is an incomplete estimate, **not billed costs**; see [cost reporting](docs/cost-report.md) for the offline report.

## 🧰 Operations and reference

| Need | Guide |
|---|---|
| Full configuration, outputs, architecture and direct Terraform commands | [Detailed operator reference](docs/aws-operator-reference.md) |
| Expanded checklist and historical reference | [Full reference](docs/README-full-reference.md) |
| End-to-end verification and teardown | [Provisioning runbook](docs/provisioning-runbook.md) |
| Bastion, IAM and upgrade guardrails | [Security guidance](docs/security-hardening.md) |
| Manual AWS CLI / Console provisioning | [Manual creation](docs/manual-creation.md) |
| Orphaned-resource emergency cleanup | [Prefix cleanup](docs/cleanup-prefix.md) |
| DNS helpers and monitoring | [DNS toolkit](scripts/ccf-dns/README.md) · [Grafana dashboard](dashboards/grafana/README.md) |
| Release history | [Changelog](CHANGELOG.md) |

⚠️ Normal destroy is blocked by the bastion destruction guard. Review the [teardown guidance](docs/provisioning-runbook.md) and verified off-host backups before maintenance; never bypass lifecycle protection.

Cloudera's product and version documentation is authoritative: see the [AWC AWS requirements](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/ccf-aws-aws-requirements.html) and [CCF AWS requirements](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-aws-aws-requirements.html).

Licensed under the [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0).

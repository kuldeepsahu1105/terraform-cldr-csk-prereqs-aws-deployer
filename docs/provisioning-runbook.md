# AWS prerequisites: automation runbook and coverage

This runbook covers **this repository's AWS prerequisites**, not installation of
CSK, CCF, AWC, or every resource those products can subsequently create.
Read [security migration](security-hardening.md) first: trusted CIDR lists reject `/0`,
SSM-only has no ingress, and workload IAM creation requires a protected boundary.
Role edits/deletes and PassRole require exact approved, boundary-protected roles,
except installer node roles created with the boundary (see security migration).
Choose exactly one creation path per deployment:

- **Terraform (recommended):** this runbook; state tracks dependencies.
- **AWS CLI or Console:** [manual creation](manual-creation.md), using the same
  input profile and generated IAM/bootstrap artifacts. Do not then apply
  Terraform over those resources without importing and reviewing a plan.
- **Emergency teardown:** [prefix cleanup](cleanup-prefix.md); not normal
  lifecycle management.

Never run provisioning or deletion from a bastion that is itself a target.
Use a separate provisioning identity, not the restricted workload IAM user.
Commands below assume Bash, AWS CLI v2, Terraform 1.9+, Python 3.9+, jq, curl,
and Make. The repository's Make wrappers require Bash 4.4+ on PATH.
The optional S3 backend lockfile feature needs Terraform 1.10+.
These commands provision chargeable resources; review before execution.

## 1. Account, source, inputs, and state

Use a clean checkout of the reviewed `main` revision. Do not run these commands
over an old feature branch or a checkout with unexplained changes.

```bash
set -euo pipefail
export AWS_PROFILE=admin             # change to your independent provisioning profile
export AWS_REGION=us-east-1
export AWS_DEFAULT_REGION="$AWS_REGION"
export AWS_PAGER=
export PREFIX=coetest                # unique 4-10 lowercase letters/digits
export EXPECTED_ACCOUNT=123456789012 # REPLACE with your target AWS account ID
export PARENT_DOMAIN=example.com     # REPLACE with a domain you control
[[ "$PREFIX" =~ ^[a-z][a-z0-9]{3,9}$ ]]
test "$PARENT_DOMAIN" != example.com
aws sts get-caller-identity
test "$(aws sts get-caller-identity --query Account --output text)" = "$EXPECTED_ACCOUNT"
git status --short
git rev-parse HEAD                  # record the reviewed revision
```

Set `EXPECTED_ACCOUNT` and `PREFIX` before continuing; the example account is not
a real deployment input. Check quotas (VPCs, EIPs, NAT, SGs, IAM policies), subnet
CIDR non-overlap, parent DNS ownership, AMI availability, and outbound HTTPS.
Record the account, region, prefix, source revision, operator and approved flags.

Configure the approved encrypted remote backend **before** initialization when
using one; never share a local state file between operators. Backend credentials
and configuration are separate from tfvars. Keep state, plans, credentials and
SSH keys private. Workspaces isolate state, not AWS account privileges.

The following input profile intentionally enables all optional AWS prerequisite
families except ACM (separate step below) and hosted CCF registration. It uses
one public and one private subnet in one AZ, not HA, and SSM-only bastion access.
Change the domain to your owned parent domain.

```bash
test ! -e "terraform.tfvars.$PREFIX"  # stop rather than overwrite existing configuration
AZ=$(aws ec2 describe-availability-zones --filters Name=state,Values=available \
  --query 'AvailabilityZones[0].ZoneName' --output text)
test "$AZ" != None
cat > "terraform.tfvars.$PREFIX" <<EOF
prefix     = "$PREFIX"
aws_region = "$AWS_REGION"
tags = { Owner = "manual-operator" }
create_vpc          = true
vpc_cidr            = "10.40.0.0/16"
create_public_subnet = true
public_subnets = [{
  name = "$PREFIX-csk-public-01"
  cidr = "10.40.0.0/24"
  az   = "$AZ"
  tags = {}
}]
private_subnets = [{
  name = "$PREFIX-csk-private-01"
  cidr = "10.40.1.0/24"
  az   = "$AZ"
  tags = {}
}]
enable_public_subnet_elb_tag             = false
enable_private_subnet_internal_elb_tag   = true
create_bastion             = true
bastion_use_eip            = true
bastion_ssm_only           = true
bastion_enable_ssm         = true
bastion_require_imdsv2     = true
bastion_include_current_ip = false
bastion_install_ccf_dns_scripts = true
create_s3_bucket            = true
s3_bucket_name              = "ccf-artifacts-$EXPECTED_ACCOUNT"
s3_bucket_advanced_features = true
create_efs          = true
create_iam_user     = true
create_iam_policies = true
parent_hosted_zone          = "$PARENT_DOMAIN"
create_public_hosted_zone   = true
create_private_hosted_zone  = true
create_parent_ns_delegation = false
create_acm_certificate     = false
write_csk_prereqs_json     = true
write_cost_report          = true
cost_use_dynamic_pricing   = false
EOF
chmod 600 "terraform.tfvars.$PREFIX"
```

`PARENT_DOMAIN` must be replaced with a domain you control. Delegation is deliberately
manual by default to avoid changing an unreviewed parent zone. Check the AMI
selector and instance type in `variables.tf` for the reviewed revision. To match
the manual recipe exactly, set:

```hcl
bastion_image_name = "ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"
bastion_instance_type = "t3.medium"
```

## 2. Initialize, plan, approve, apply

```bash
terraform init
terraform workspace list
# First deployment only; use `terraform workspace select "$PREFIX"` on subsequent runs.
terraform workspace new "$PREFIX"
test "$(terraform workspace show)" = "$PREFIX"
terraform fmt -check
terraform validate
umask 077
terraform plan -var-file="terraform.tfvars.$PREFIX" -out="$PREFIX.plan"
terraform show -no-color "$PREFIX.plan"
# STOP: verify account, region, names, flags, replacements, IAM scope and costs.
# For an existing bastion, allow ingress-rule removal but reject destruction/
# replacement of the instance, SG, EIP, keys, profile and supporting resources.
terraform show -json "$PREFIX.plan" | jq -e '
  [.resource_changes[]?
   | select(.address | startswith("module.bastion."))
   | select(.type != "aws_vpc_security_group_ingress_rule")
   | select(.change.actions | index("delete"))] | length == 0'
terraform apply "$PREFIX.plan"
terraform output
```

If a workspace already exists, select it; do not create a different one to get
past an error. Applying the saved plan uses its approved values. Do not pass new
tfvars to `apply "$PREFIX.plan"`. Store/clean the plan as sensitive data.
Equivalent interactive Make flow is `make init-config PREFIX=...`, edit tfvars,
`make validate PREFIX=...`, `make plan PREFIX=...`, `make apply PREFIX=...`;
Make re-plans for apply, so review that displayed plan too.

For the optional YAML input, copy `terraform-inputs.yaml.sample` to
`terraform-inputs.<PREFIX>.yaml`, restrict its permissions and edit it. Use
`make plan PREFIX=<PREFIX> YAML_CONFIG=terraform-inputs.<PREFIX>.yaml PLAN_FILE=<PREFIX>.plan`,
review the saved plan including the stop gate above, then
`make apply PREFIX=<PREFIX> PLAN_FILE=<PREFIX>.plan`. The YAML prefix must match
`PREFIX`; unknown keys fail. Terraform's `yamldecode` subset is supported,
not HCL expressions or multiple YAML documents. YAML planning rejects
`terraform.tfvars`, `terraform.tfvars.json`, and `*.auto.tfvars[.json]` in
the Terraform root; move them elsewhere before planning. Omitted values may
still come from Terraform environment variables or CLI arguments, otherwise
they use defaults. Review those inputs and the saved plan. Terraform and Python
3 are required. The temporary converted input
is permission-restricted and removed after planning; YAML and saved plans may
contain secrets and must be protected. YAML is not supported by Make destroy,
onboarding, or direct `terraform -var-file`.

For the single-entry-point bastion, do not approve any destroy/recreate action.
The HTTP opt-out changes ingress rules only; keep instance, subnet, key mode,
profile, SG and EIP settings unchanged. Existing `prevent_destroy`, EC2
termination protection and ignored AMI/bootstrap changes remain in place.
Before applying tighter rules, verify your actual operator CIDR and a working
SSM recovery session; port-80 removal can still interrupt anything using HTTP.
Do not remove lifecycle guards or change state/workspaces to bypass a rejected
replacement. The check above is a stop gate, not a complete availability guarantee.

## 3. Validate and hand off

```bash
VPC_ID=$(terraform output -raw vpc_id)
aws ec2 describe-vpcs --vpc-ids "$VPC_ID" --query 'Vpcs[].{ID:VpcId,CIDR:CidrBlock,State:State}'
aws ec2 describe-subnets --filters "Name=vpc-id,Values=$VPC_ID" \
  --query 'Subnets[].{ID:SubnetId,AZ:AvailabilityZone,CIDR:CidrBlock,PublicIP:MapPublicIpOnLaunch,Tags:Tags}'
terraform output -raw bastion_ssm_connect_command
```

Run the printed SSM command; confirm `sudo cloud-init status --wait --long`,
`aws --version`, `python3 --version`, interactive virtualenv activation, and
`ls ~/ccf-dns`. A degraded cloud-init result needs inspection of
`/var/log/cloud-init-output.log`; do not equate an EC2 running state with
successful software installation.

Verify NAT availability, both route associations and default routes, EFS
encryption/available mount targets in each private-subnet AZ, S3 versioning/
encryption/public-access block, the five restricted-user managed policies,
bastion instance profile, and EIP association. Use the CLI verification steps in
[manual creation](manual-creation.md#verification-and-handoff) for those checks.
Do not print or paste secrets. Transfer the `0600` IAM credentials file and
prerequisites JSON only through your approved secure channel.

The instance role and restricted user are **different identities**:
`aws sts get-caller-identity` must identify the principal whose permissions are
being debugged. A successful role policy change does not update user policies,
or vice versa. Current bastion grants include EC2 instance and ELB discovery,
plus configured Route 53 record access; it is not an administrator role.

## 4. DNS, certificate, and optional modes

| Choice | Required inputs/actions |
|---|---|
| Same-account delegation | Set the real `parent_hosted_zone`; after review set `create_parent_ns_delegation=true`. |
| Cross-account delegation | Also set `parent_hosted_zone_role_arn`; verify the role trust and parent-zone record permissions. Cleanup of that parent delegation requires the parent account separately. |
| Manual delegation | Keep delegation false; copy the child public zone's four NS values into an NS record for `<prefix>.<parent>` in the parent zone. Never use private-zone NS values. |
| ACM | Once delegation resolves publicly, set `create_acm_certificate=true`, review/apply. Apex plus wildcard DNS validation uses the created public zone. Certificate validation may time out if delegation is not live. |
| Reused zones | Disable corresponding zone-creation flags and supply real `existing_public_hosted_zone_id` / `existing_private_hosted_zone_id`; placeholders are not valid IDs. Associate reused private zones with the VPC separately if needed. No new ACM via this module when public-zone creation is off. |
| Existing VPC | `create_vpc=false`, real `existing_vpc_id`, non-overlapping explicit subnets. Do not create another IGW in a VPC that already has one; review the private-only/VPN routing alternative. |
| VPN/private-only | `create_public_subnet=false`, `create_bastion=false`; external VPN/DC and egress routing are operator-managed. |
| HA | Explicit subnet arrays, one private subnet per AZ for EFS targets. Terraform creates one NAT per public subnet and assigns private routes round-robin. Validate cross-AZ routing and cost; the single-AZ recipe is not HA. |
| Bastion ingress | Set `bastion_ssm_only=false`, supply a nonempty valid trusted IPv4/IPv6 allowlist (no `/0`), and choose generated/reused private key. Ports 22/443 remain allowlisted. Port 80 defaults off; `bastion_enable_http` permits trusted CIDRs, while `bastion_http01_enabled` separately permits public IPv4 TCP 80 for bastion HTTP-01. SSM-only creates no inbound rules and cannot enable public HTTP-01. Application cert-manager HTTP-01 remains independent. Review [migration guidance](security-hardening.md) before applying. |
| Legacy CSK public subnet discovery | Opt in to `enable_public_subnet_elb_tag=true` only when required. Never place `internal-elb` on public subnets. |
| Optional resources off | Disable S3/EFS/IAM/bastion flags deliberately. Managed IAM policies require `create_iam_user=true`; inspect missing output values before installer handoff. |
| Hosted CCF registration | Default off. Follow `terraform.tfvars.sample`: manual mode validates the handoff but does not register remotely; external mode requires an approved transport and verified endpoint/auth contract. Do not invent an API or store robot/AWS secrets in tfvars. |

DNS/Caddy helpers: [toolkit guide](../scripts/ccf-dns/README.md).
Preview the chosen script before live changes. DNS aliases need the current NLB
`CanonicalHostedZoneId`, not your Route 53 zone ID. Load balancers/target groups
are created by downstream installers/controllers, not these prerequisites.
Caddy validation/reload applies only when producing a live Caddy configuration;
do not expose the bastion until intended DNS, ports and certificates are ready.

## 5. Updates and failures

Keep the original backend, workspace, tfvars and source revision history.
Use a newly reviewed plan for every update. Current `main` intentionally ignores
bastion AMI/user-data changes on existing instances; pulling bootstrap fixes does
not reinstall a running bastion. Follow an approved in-place software update or
replacement procedure. Do not remove protection just to get a plan through.

| Symptom | Action |
|---|---|
| IAM AccessDenied | Check caller identity, approved policy attachment, SCP/boundary/session policy and explicit denies; apply prerequisites with the provisioning identity. |
| Resource already exists | Inspect ownership and state; import or use supported reuse inputs. Do not delete it based on name alone. |
| Partial apply | Preserve state, fix the root error, and re-plan in the same workspace. Never destroy to hide an apply failure. |
| Bucket create conflict | Check global name uniqueness and concurrent S3 operations; use a unique suffix, not repeated parallel creates. |
| Missing DNS resolution | Verify delegation, private VPC association, DNS support/hostnames, and public versus private zone IDs. |
| Registration transport failure | Preserve secure handoff; retry only under the verified external contract. Terraform cannot roll back a remote registration automatically. |

## 6. Normal and emergency teardown

Back up data and uninstall downstream services/controllers first (including
ELBs, target groups, EFS access points, persistent volumes). Preserve the backend,
tfvars, keys, credential records and ownership inventory until teardown finishes.

**Current `main` protects the bastion:** EC2 API termination protection,
Terraform `prevent_destroy`, and a root disk retained on termination.
Normal `terraform destroy` will stop at that guard. After explicit approval to
destroy the bastion, change `prevent_destroy` in the working source through your
normal review process and disable EC2 termination protection. These are separate
controls. Record all attached volume IDs first; retained root disks must be
backed up and deleted explicitly afterwards. Do not assume disabling one guard
disables the other.

```bash
# Inspect first; substitute the reviewed instance ID.
aws ec2 describe-instances --instance-ids "$BASTION_ID" \
  --query 'Reservations[].Instances[].BlockDeviceMappings'
# Only after destructive approval:
aws ec2 modify-instance-attribute --instance-id "$BASTION_ID" --no-disable-api-termination
# With reviewed source guard change and original workspace/configuration:
terraform plan -destroy -var-file="terraform.tfvars.$PREFIX" -out="$PREFIX.destroy.plan"
terraform show -no-color "$PREFIX.destroy.plan"
terraform apply "$PREFIX.destroy.plan"
```

Nonempty buckets/zones may need deliberate `prereqs_force_destroy=true`;
do not enable casually. S3 Object Lock, MFA Delete, EFS replication and other
service protections need separate approved handling. If state is missing, use
[emergency prefix cleanup](cleanup-prefix.md) in preview mode, inspect exact IDs,
then decide whether to execute. The prefix script does not reconcile Terraform
state or uninstall unsupported services.

## Coverage ledger

| Resource family created here | Automated creation | Manual instructions | Teardown coverage |
|---|---|---|---|
| VPC, DNS attributes, IGW | `network` | CLI/Console network steps | Terraform; prefix-owned VPC/IGW only |
| Public/private subnets, tags, routes, route tables/associations | `network` | Network steps and mode table | Terraform; associations before tables/subnets |
| NAT gateways and their EIPs | `network` | Network steps | NAT deletion wait before EIP release |
| Intra-cluster SG and rules | `network` | Security group steps | Rules before groups; shared blockers reported |
| Bastion EC2, EBS, EIP, optional SSH key, instance profile/role/policies | `bastion` | Bastion steps, generated trust/inline policies/bootstrap | Protected teardown above; attached disks included in emergency preview |
| Bootstrap, DNS/Caddy toolkit, local private key | template/provisioner | Rendered user data; SSH option | Instance termination; local key deletion is manual |
| S3 bucket, versioning, encryption, public access block, lifecycle | `storage` | S3 steps | All versions/markers/multipart uploads before bucket |
| Encrypted EFS, SG/rules, mount targets | `efs` | EFS steps | Access points/targets before filesystem; data permanently lost |
| Public/private zones, VPC association, parent NS delegation | `dns` | DNS steps | Records before zones; same-account matching NS; cross-account manual |
| ACM apex/wildcard certificate and validation records | `dns/acm.tf` | Optional ACM steps | Certificate after ELB; DNS records with zone |
| Restricted IAM user/access key, five policies/attachments | `identity` | Rendered JSON, IAM steps | Credentials/inline policies/attachments before identities/policy versions |
| JSON credentials/prerequisites, cost reports | root outputs/local files | Manual secure inventory; cost tool needs its own inputs | Local files never removed by emergency script |
| Hosted CCF registration contract/transport | optional module | Mode table; approved external integration | Remote unregister is external/manual |
| ELB/listeners, target groups, ASGs/templates, ENIs/endpoints | **Downstream**, not provisioned here | Do not create placeholders for installers | Prefix cleanup supports listed resources; service owners first |

This ledger is not a guarantee of zero resources remaining in AWS. Shared,
custom-named, cross-account, unsupported-service and untagged detached resources
require explicit review. Check all used regions and global IAM/Route 53 after
teardown; a successful cleanup process is not proof of account-wide emptiness.

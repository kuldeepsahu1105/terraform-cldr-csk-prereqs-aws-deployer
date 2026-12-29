# Security guardrails and migration

See [before/after audit](../SECURITY-REVIEW.md). This change deliberately restricts
**inbound** bastion traffic, not egress/default routes. It also keeps workload IAM
create/edit/delete while requiring boundary protection and explicit role approval.
Use current `main`, not the unchanged `awc-ga-2.0` tag.

## Bastion inbound

```hcl
# Prefer SSM-only: no TCP 22/80/443 ingress.
create_bastion = true
bastion_enable_ssm = true
bastion_ssm_only = true
bastion_ssh_allowed_cidrs = []
```

For SSH, set `bastion_ssm_only=false` and a nonempty list of valid trusted IPv4/IPv6
CIDRs. Use actual approved operator addresses, never documentation example IPs.
`0.0.0.0/0`, `::/0`, noncanonical `/0`, malformed networks and empty SSH lists
fail plan validation. Trusted IPv6 is emitted as `cidr_ipv6`, never `cidr_ipv4`.
This does not enable IPv6 on the VPC/subnets/instance; IPv6 connectivity must
already be configured separately.
Operator-IP inclusion can append a `/32` but does not remove this requirement.
TCP 80 is disabled by default (`bastion_enable_http=false`). If explicitly enabled,
it uses the same trusted allowlist and is still omitted in SSM-only mode.
Separately, `bastion_http01_enabled=true` permits public IPv4 TCP 80 on the
bastion SG for HTTP-01. It requires `create_bastion=true` and
`bastion_ssm_only=false`; incompatible settings fail planning. It never opens
IPv6, and SSH/HTTPS remain restricted. The two HTTP flags can be enabled
together; disable both to remove all HTTP rules. This opens a public service
port: enable it only when needed and operate an appropriate HTTP-01 responder.
Neither flag installs or configures a responder or application cert-manager.
Application HTTP-01 remains independent on its own ingress.

Apply using the original workspace, backend and provisioning identity. Check all
SGs attached to existing bastions; deleting one public rule does not negate a
public rule in another SG. Historical count-addressed and public-CIDR-keyed HTTP
rules move to the dedicated public HTTP-01 resource; trusted keys keep their addresses.
With the new opt-in off, the old public rule is removed. Review a saved plan
before applying: verify the expected HTTP rule changes, no duplicate public
rules, and no bastion instance or security group replacement or destruction.
Resolve unmanaged or independently managed duplicate rules before enabling
the public rule. Preserve the bastion's destruction guards.

The standalone SG and public HTTP-01 source contract files are also used by
saved-plan validation in the E2E automation; coordinate changes to their v1
contents with that consumer.

## Workload IAM: two-stage approval

Installer node roles do not need this: a role created with the boundary can get
its policies immediately, and prefix `*-controlplane`/`*-worker` roles can be
passed to EC2 and deleted. Use the steps below for any other workload role.

1. With `iam_approved_role_arns=[]`, review/apply to create the workload boundary
   and update the restricted IAM policy. New CreateRole calls must provide the
   `iam_workload_boundary_arn` output. Provisioning operators review trust policies
   and role permissions, not merely the role name.
2. For an existing workload role, independently inspect its trust and attached/
   inline policies, then attach the boundary with the provisioning identity:

```bash
# Original prerequisites workspace and independent provisioning/admin profile.
BOUNDARY_ARN=$(terraform output -raw iam_workload_boundary_arn)
ROLE_NAME=REPLACE_WITH_REVIEWED_WORKLOAD_ROLE
aws iam get-role --role-name "$ROLE_NAME"
aws iam list-attached-role-policies --role-name "$ROLE_NAME"
aws iam list-role-policies --role-name "$ROLE_NAME"
# Only after review; do not put this boundary on arbitrary admin/service roles.
aws iam put-role-permissions-boundary --role-name "$ROLE_NAME" \
  --permissions-boundary "$BOUNDARY_ARN"
aws iam get-role --role-name "$ROLE_NAME" \
  --query 'Role.{Arn:Arn,Boundary:PermissionsBoundary}'
```

3. Add that exact role ARN to `iam_approved_role_arns` in tfvars and review/apply.
   Terraform rejects approval of a nonexistent, unbounded or mismatched role.
   Only then can the restricted user edit/delete it, attach approved policies,
   manage inline policy contents or PassRole for the supported services.

```hcl
# Replace with a reviewed real ARN; no wildcard or role path.
iam_approved_role_arns = ["arn:aws:iam::123456789012:role/coetest-workload"]
```

Installer creation example (restricted user, separate credential context):

```bash
# TRUST_FILE is the reviewed service trust JSON, not an arbitrary principal.
aws iam create-role --role-name "$ROLE_NAME" \
  --assume-role-policy-document "file://$TRUST_FILE" \
  --permissions-boundary "$BOUNDARY_ARN"
```

New roles become editable/passable after step 3. After deleting an approved role,
remove its ARN from configuration before the next prerequisites apply.
Recreation must again specify the required boundary. The restricted user cannot
remove/replace boundaries or modify/delete its five guardrails or boundary
policy. Custom prefix-scoped policies retain version update/edit/delete
permissions, but cannot elevate a bounded role beyond the ceiling.

Only `AmazonSSMManagedInstanceCore` is allowed for AWS-managed policy attachment;
other required AWS policies need explicit source review, not wildcard restore.
The boundary allows IAM reads, not IAM writes or role chaining. Workloads needing
additional actions must get a reviewed provisioner boundary update. Do not add
AdministratorAccess. Keep an independent administrator for recovery, and inspect
workload behavior after migration: no live installer compatibility certification
is implied.

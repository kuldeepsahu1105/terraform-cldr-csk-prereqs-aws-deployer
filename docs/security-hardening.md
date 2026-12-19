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
This deployment no longer uses Caddy; this flag does not remove legacy bootstrap
software or configure application cert-manager. Application HTTP-01 may remain
unchanged on its independent reachable ingress. Do not reopen bastion ingress
for certificate validation; a challenge routed through it would be blocked.

Apply using the original workspace, backend and provisioning identity. Check all
SGs attached to existing bastions; deleting one public rule does not negate a
public rule in another SG. Preserve the bastion's destruction guards.

## Workload IAM: two-stage approval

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

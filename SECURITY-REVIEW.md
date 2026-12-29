# Security review: inbound bastion and IAM guardrails

Review date: 2026-12-19. Baseline: `4a7a6df` on `main`. This is a bounded source
review and regression-tested hardening change, not a penetration test or
certification that every AWS configuration is safe. The repository's published
`awc-ga-2.0` release/tag is unchanged and does not contain these fixes.

## Before

| # | Severity | File | Lines | Vulnerability | Confidence |
|---|----------|------|-------|---------------|------------|
| 1 | 🟠 HIGH | `modules/identity/main.tf` | 34–36, 343–356, 401–415 | Restricted user could attach AWS administrator policies to matching roles and pass the roles to EC2 | 9/10 |
| 2 | 🟡 MEDIUM | `modules/bastion/main.tf` | 32–36 | Empty trusted inbound allowlist fell back to `0.0.0.0/0`; no root/module validation rejected unrestricted CIDRs | 10/10 |
| 3 | 🟡 MEDIUM | `modules/bastion/main.tf` | 300–307 | Internet TCP 80 ingress existed even for an SSM-only bastion | 10/10 |

## After: implemented controls

1. Root and direct bastion module inputs reject invalid CIDRs and all IPv4/IPv6
   `/0` forms, including `::/0` and noncanonical `203.0.113.10/0` or `2001:db8::1/0`.
   Trusted IPv6 rules use `cidr_ipv6` only. SSH-enabled creation needs
   a nonempty explicit trusted allowlist. Automatic operator-IP discovery cannot
   substitute for that required list. Explicit operator IPs must be a host or
   `/32`.
2. TCP 22, 443 and trusted opt-in 80 use the approved allowlist. TCP 80 defaults
   off; `bastion_http01_enabled=true` separately permits public IPv4 TCP 80.
   SSM-only rejects public HTTP-01 and creates no bastion
   inbound rules. Outbound `0.0.0.0/0` and Internet/NAT default routes are unchanged.
3. Workload CreateRole requires the provisioner-managed permissions boundary.
   Unbounded creation and boundary removal/replacement are denied. The boundary
   permits workload actions but not IAM writes, PassRole or STS AssumeRole;
   attaching a more permissive inline/custom policy cannot exceed that ceiling.
4. Arbitrary role edits and PassRole are available only for exact
   `iam_approved_role_arns`; Terraform fails if an approved role lacks this
   stack's boundary or is not the exact ARN. So that installers can finish in one
   run, the user may also manage inline/attached policies on prefix roles that
   carry the boundary, and delete, tag and pass (to EC2 only) prefix roles named
   `*-controlplane` or `*-worker`. Residual risk: AWS cannot condition delete,
   tag or PassRole on the boundary, so any role with those names is covered.
   The boundary also allows the node controller actions (routes, snapshots, ACM,
   KMS describe, WAF association and ELB service-linked role creation).
5. Only `AmazonSSMManagedInstanceCore` remains AWS-managed attachable by the
   restricted user. Prefix-scoped customer policies may still be created,
   updated and deleted, but explicit Deny protects the five provisioner guardrail
   policies and the boundary from content/version changes or deletion.
6. Role/profile/policy management uses resource ARNs instead of unsupported
   name-only condition shortcuts. Service-linked role creation is limited to ELB
   and Auto Scaling. These AWS-owned roles remain a service exception, not
   arbitrary administrator role creation.

## Migration, compatibility and limitations

- **Apply with the original provisioning identity/workspace.** Existing deployed
  ingress and policies are not changed by a Git push. Review destruction/replacement
  of old port-80 rules and all IAM changes.
- Existing workload roles must receive the boundary from the independent
  provisioning identity before their ARNs are approved. Do not approve an
  administrator role merely because it shares the prefix. Installer CreateRole
  requests must supply `PermissionsBoundary`; IAM-dependent installers may need
  adaptation and are not live-validated here.
- Restricted users retain create/edit/delete as documented, but cannot alter
  their own provisioner policies. Boundary changes are provisioning-only.
  The generated boundary is the workload permission ceiling, not an administrator
  policy. It is not attached to the bastion or workload IAM user as an identity
  policy.
- Port 80 defaults off. Public bastion HTTP-01 requires an explicit opt-in and
  an independently configured responder. Application cert-manager HTTP-01 is
  separate and may remain unchanged if it has its own reachable ingress.
- A `/1` or other very broad nonzero network is not automatically a trusted
  network. Operators must choose the smallest approved CIDRs. These checks do not
  constrain manual AWS changes, unrelated SGs, downstream controllers, or unions
  of multiple broad networks. Never describe them as foolproof.
- Other SGs attached to the bastion, existing IAM grants, SCPs/boundaries, and
  service permissions still require account review. Workload EC2/ELB permissions
  remain broader than the bastion's read-only role; this is not an account-wide
  least-privilege audit.
- Repo visibility, existing public releases and deployed AWS resources were not
  changed by this review. Keep automation private pending independent security
  approval; do not assume publication implies operational safety.

## Evidence and validation

Regression checks cover rejected inbound values and empty SSH configuration,
trusted TCP rules, no SSM-only ingress, unchanged egress, required role boundary,
denied boundary/guardrail modification, no wildcard AWS-managed attachment,
exact PassRole ARNs and rejected unbounded approved roles. IAM policy documents
are rendered by the real AWS provider with offline caller/role overrides.
The generated boundary is checked against the 6,144-character managed-policy
limit. No AWS provisioning, destructive cleanup, or IAM simulator calls were run.
See [security migration](docs/security-hardening.md) for the operational procedure.

Executed after the HTTP opt-out follow-up: Terraform validation and the full
Terraform suite passed (26 runs). The two stale `bastion_naming` assertions were
updated for the existing discovery/action set; additional checks retain exact
zone scope, AAAA-only deletion and read-only GetChange. The Route 53 policy itself
was not changed by this follow-up. Python lifecycle/cleanup/exporter tests passed
(29 tests), including refusal of explicit instance replacement or disabling an
existing bastion, ignored AMI/bootstrap changes, and an HTTP-flag change on an
existing mock bastion. No live AWS change or compatibility validation is implied.

The HTTP opt-out changes only ingress-rule selection: no instance, bootstrap,
security-group attributes, EIP, key or profile modifications. Existing instance
`prevent_destroy` and termination protection remain unchanged. The runbook's
saved-plan gate rejects deletion/replacement of bastion resources other than
ingress rules and was checked against five representative action sets. A live
saved plan must still be reviewed for drift, lockout and IAM compatibility;
source checks and mock tests are not a zero-risk availability guarantee.

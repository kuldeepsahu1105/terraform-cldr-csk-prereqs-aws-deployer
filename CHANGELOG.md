# Changelog

## Unreleased

- Fix `Workload boundary exceeds AWS managed-policy size`: compact the boundary's
  S3 bucket-metadata reads so it fits the 6,144 character limit.
- Add `make man [TOPIC=...]`, a man-style operator manual (`docs/MANUAL.md`).

- Fix CSK install failing with `AccessDenied` on node roles: the restricted user
  can manage policies on boundary-protected prefix roles and delete/pass prefix
  `*-controlplane`/`*-worker` roles; the boundary allows node controller actions.
  `prereqs.json` now exports `iam_workload_boundary_arn`. Run
  `make prereqs-apply` to update existing stacks.
- New bastion bootstrap retries Ansible Galaxy and, if it stays unavailable,
  installs the collections from the PyPI `ansible` package.
- Fix new bastion bootstrap failing with `EXPKEYSIG`: install kubectl from the
  current stable Kubernetes apt repository instead of the retired `v1.30` one.
  Existing bastions are not changed (`user_data` is ignored after creation).
- Support optional YAML input for Make plans, with a reviewed saved plan required
  for applying those inputs; existing tfvars commands remain unchanged.
- Add default-off `bastion_http01_enabled` for public IPv4 TCP 80 on a created,
  non-SSM-only bastion, independently of trusted HTTP and application ingress.
  Preserve the legacy public HTTP rule's state address via a move.
- Reject unrestricted IPv4/IPv6 bastion trusted CIDRs, including noncanonical `/0`;
  trusted IPv6 uses family-correct rules. TCP 22/443 and trusted optional 80 share the allowlist;
  SSM-only has no ingress. Outbound/default routes are unchanged.
- Require a protected workload IAM boundary and exact approved roles for
  edits/deletes, attachment and PassRole; prevent changes to guardrails and
  unrestricted AWS-managed policy attachment.
- Update manual/automated runbooks and IAM artifact generation. Review the
  [before/after audit](SECURITY-REVIEW.md) and
  [required migration](docs/security-hardening.md) before applying.
- Bastion HTTP ingress defaults off; `bastion_enable_http=true` explicitly opts
  in to trusted-CIDR TCP 80 access outside SSM-only mode. This does not change
  application cert-manager's independent HTTP-01 configuration.
- Repair stale Route 53 regression assertions and document a saved-plan gate
  rejecting bastion destruction/replacement. Instance, SG, EIP, key, profile
  and bootstrap configuration are unchanged by the HTTP opt-out.

## awc-ga-2.0 — 2026-12-03

Initial published release of the AWS prerequisites deployer for CSK, CCF and
AWC. This is a release snapshot, not an exhaustive history of every earlier
commit.

### Included

- Modular Terraform for networking, Route 53, storage, IAM and an optional
  bastion, with workspace-oriented deployment and prerequisite outputs.
- Optional bastion Elastic IP, SSM access, installer bootstrap and CCF/AWC DNS
  helpers. Route 53 and load-balancer discovery permissions support DNS
  reconciliation.
- Restricted workload IAM policies, including Glue access, scoped Route 53
  changes, bucket-level S3 discovery and stack-scoped object access.
- Offline cost reporting, an operator dashboard, automated and manual creation
  runbooks, and a preview-first emergency prefix cleanup tool.

### Operator notes

- `bastion_use_eip` defaults to `true`. Enabling it for an existing bastion can
  change its public IP; plan DNS and connectivity changes before applying.
- Bastion EC2 termination protection, Terraform `prevent_destroy`, and a
  retained root volume require an approved teardown procedure. Existing
  bastions do not automatically receive AMI or bootstrap updates.
- IAM policy updates require a reviewed Terraform apply. Cleanup is destructive
  when executed and does not reconcile Terraform state.

See the [release notes](docs/releases/awc-ga-2.0.md), [provisioning runbook](docs/provisioning-runbook.md)
and [cleanup guide](docs/cleanup-prefix.md) for details.

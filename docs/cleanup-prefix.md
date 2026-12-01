# Emergency prefix cleanup

Prefer `make destroy PREFIX=coecldr` when the original Terraform state and
configuration are available, subject to the
[bastion's explicit destruction guards](provisioning-runbook.md#6-normal-and-emergency-teardown).
For downstream AWC/CCF workloads, use their normal
uninstall first. `scripts/cleanup-prefix.py` is a **destructive recovery tool** for
leftover resources, not a replacement for Terraform or Kubernetes ownership.

Requires Python 3.9+ and AWS CLI v2. Run from your workstation using an independent
provisioning/admin identity with inventory and delete access for the listed
services. Do not run from the selected bastion or as its restricted IAM user:
cleanup terminates that bastion and deletes that user and its credentials.
No additional Python packages are needed.

```bash
# Preview only. No AWS resources are changed.
python3 scripts/cleanup-prefix.py coecldr --region us-east-1 --profile admin

# After reviewing every target and taking backups:
python3 scripts/cleanup-prefix.py coecldr --region us-east-1 --profile admin --execute
```

`--profile` is optional if your normal AWS credential chain already selects the
independent provisioning identity. Execution requires an interactive terminal
and typing `DELETE <account-id> <prefix> <region>` exactly. There is deliberately
no unattended confirmation switch.

## Selection and scope

- Names or `Name` tags must start with `<prefix>-` or `ccf-restricted-<prefix>-`,
  not merely contain the prefix. Kubernetes `owned` cluster tags and
  `elbv2.k8s.aws/cluster` / `eks:cluster-name` tags also identify matching cluster
  resources. Review these carefully: matching a prefix is **not proof** that this
  Terraform deployment created a resource.
- Regional services are scanned in the explicit region. Only matching S3 bucket
  names in that region are selected. IAM and Route 53 are account-global:
  make sure selected identities and zones are not shared with other deployments
  or regions.
- Route 53 hosted zones require both `<prefix>.` at the start of their DNS name
  and a matching `Name` tag. All records in selected zones are removed, except
  apex NS/SOA which disappear with the zone. Parent NS delegations are removed
  only in the same account and only when their name servers exactly match the
  selected child zone. Cross-account delegations must be removed separately.
- Existing/shared VPCs, hosted zones, and untagged/custom-named resources are not
  swept just because they contain selected workloads. Records in reused zones
  must be removed separately. Requester-managed ENIs are left to their owning
  services. Volumes and non-requester-managed ENIs attached to selected instances
  are also inventoried by ID even without tags. This includes the retained root
  disks on current `main`. Detached volumes need matching tags to be found;
  save the original preview before termination so you retain untagged disk IDs
  if a run is interrupted.
- Selected resources with foreign IAM-policy attachments, shared instance
  profiles, or volumes/ENIs/EIPs attached to unselected resources are rejected.
  IAM users with MFA and policies used as permissions boundaries require manual
  handling. Default VPCs and service-linked IAM roles are not deleted.

## Deletion order

Auto Scaling groups stop first, followed by EC2 termination and wait, classic/v2
load balancers, target groups, EFS access points and mount targets then filesystems,
ACM certificates, S3 buckets, DNS, VPC endpoints, NAT gateways and wait, EIPs,
non-requester-managed ENIs, selected volumes, key pairs, launch templates and launch
configurations, security-group rules then groups, route-table associations and
tables, subnets, network ACLs, internet gateways, and VPCs. IAM instance profiles,
roles, users, groups, and customer-managed policies are removed last.
ELB listeners are removed with their load balancer; target groups are deleted
afterwards. Default VPC route tables, SGs and ACLs are left to VPC deletion.

S3 deletion includes multipart uploads, **all object versions and delete markers**.
IAM cleanup removes inline policies, attached-policy relationships, user access
keys, signing certificates, SSH keys, service-specific credentials, console login
profiles, group membership, and nondefault managed-policy versions. AWS-managed
policies and unselected IAM groups are never deleted.

## Limits and failure recovery

**Back up first. S3, EFS, volume, credential, and DNS deletion is irreversible.**
Stop installers, Kubernetes controllers, and other reconcilers before cleanup.
The tool does not dismantle EKS, CloudFormation, RDS, EBS snapshots/AMIs, backups,
peering/transit gateways, VPNs, or every possible AWS service. Such dependencies
can block the listed deletions. Protection settings (EC2/ELB deletion protection,
S3 Object Lock/MFA Delete, IAM MFA, EFS replication, etc.) are not bypassed.
Remove blockers through their owning service before retrying.
Current `main` enables EC2 termination protection on the bastion. This script
does not disable it. After backup and explicit destructive approval, use the
normal runbook's `modify-instance-attribute --no-disable-api-termination` command.
Terraform `prevent_destroy` applies to Terraform only, not this script, while
EC2 termination protection applies to both. The retained root disk is still
selected for deletion by this script.

To keep a private inventory of the proposed IDs (contains metadata, not secret
access keys):

```bash
umask 077
python3 scripts/cleanup-prefix.py coecldr --region us-east-1 --profile admin \
  > coecldr-cleanup-preview.txt
cat coecldr-cleanup-preview.txt
```

Inventory is read before confirmation. Errors stop execution with nonzero status;
they are not reported as success. Earlier steps may already be complete, and
deletions cannot be rolled back. AWS dependencies are retried for a bounded time.
Do not change resources while this runs. If a dependency fails, resolve it and
run preview again; the next run discovers the remaining resources.

Re-run preview after completion and inspect the AWS console for unsupported,
untagged, cross-region, or otherwise unmatched leftovers. This script does **not**
delete local credentials files, SSH private keys, or change Terraform state.
Reconcile the original state before any future Terraform apply.

# awc-ga-2.0

AWS prerequisites release for Cloudera CSK, CCF and AWC. This is the first
published release snapshot of this repository; it does not install downstream
clusters or cover other cloud providers.

## Highlights

- Terraform modules compose VPC networking, public/private subnets, NAT and
  routing, security groups, S3, encrypted EFS, IAM, Route 53, optional ACM and
  an optional bastion. Existing VPC and hosted-zone modes are documented.
- The bastion supports SSM and an optional Elastic IP, installer tooling,
  CCF/AWC DNS helpers, Route 53 reconciliation, and read-only EC2/load-balancer
  discovery.
- Restricted IAM policies include Glue and resource discovery, Route 53 zone
  access, S3 bucket-level reads across buckets, and full object permissions
  limited to the stack bucket.
- Offline cost reports, Grafana dashboard, Terraform automation runbook,
  AWS Console/CLI creation guide, and preview-first emergency cleanup are
  included.

## Upgrade and operational considerations

- **Review existing state and configuration before applying.** Use the original
  backend, workspace and provisioning identity. Pulling code alone does not
  update IAM policies or live infrastructure.
- `bastion_use_eip` defaults to `true`. Associating an EIP with an existing
  bastion can change its public IP and interrupt SSH or DNS; review the plan
  and coordinate dependent records. Removing an EIP can leave an instance
  without a public IP; plan recovery.
- The bastion has EC2 termination protection and Terraform `prevent_destroy`;
  its root volume is retained on termination. AMI and user-data changes are
  ignored for existing bastions. Follow the approved update and teardown
  procedures rather than assuming a normal apply or destroy changes them.
- Public subnet internal load-balancer tags are removed by a reviewed apply;
  private subnet tagging retains its configured behavior.
- Route 53 reuse requires real existing hosted zone IDs; placeholders do not
  grant access. Bastion role permissions and restricted-user policies are
  separate; check the command's actual AWS caller identity.
- Prefix cleanup previews by default. Execution can permanently delete S3
  versions, EFS data, volumes, DNS and IAM credentials. It is not a substitute
  for Terraform state or downstream uninstall, and does not cover every
  possible AWS resource.
- Hosted CCF registration is optional and defaults off. Manual mode validates
  the handoff but does not make a registration request.

## Documentation

- [Quick start and prerequisites](https://github.com/kuldeepsahu1105/terraform-cldr-csk-prereqs-aws-deployer/blob/awc-ga-2.0/README.md)
- [Automation and lifecycle runbook](https://github.com/kuldeepsahu1105/terraform-cldr-csk-prereqs-aws-deployer/blob/awc-ga-2.0/docs/provisioning-runbook.md)
- [Manual AWS Console and CLI creation](https://github.com/kuldeepsahu1105/terraform-cldr-csk-prereqs-aws-deployer/blob/awc-ga-2.0/docs/manual-creation.md)
- [Emergency prefix cleanup](https://github.com/kuldeepsahu1105/terraform-cldr-csk-prereqs-aws-deployer/blob/awc-ga-2.0/docs/cleanup-prefix.md)
- [Cost report](https://github.com/kuldeepsahu1105/terraform-cldr-csk-prereqs-aws-deployer/blob/awc-ga-2.0/docs/cost-report.md)
- [Changelog](https://github.com/kuldeepsahu1105/terraform-cldr-csk-prereqs-aws-deployer/blob/awc-ga-2.0/CHANGELOG.md)

The latest main Terraform CI run before this release was cancelled; the prior
run failed its formatting check, which was subsequently addressed in commit
`758467d`. A completed passing CI run was not established before publication.

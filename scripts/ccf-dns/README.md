# CCF DNS and Caddy toolkit

These scripts manage CCF and AWC Route53 records and generate bastion Caddy
snippets. They are manual operator tools and are not invoked by Terraform.

## Table of contents

- [Ownership boundary](#ownership-boundary)
- [Credentials and requirements](#credentials-and-requirements)
- [Execution order](#execution-order)
- [Where to run each step](#where-to-run-each-step)
- [Examples](#examples)
- [Optional external-dns values](#optional-external-dns-values)

## Ownership boundary

Choose exactly one lifecycle owner for each hosted zone and record:

- **Terraform:** preferred for normal deployments. Do not run these scripts
  against zones or records managed by Terraform state.
- **Scripts:** use only when the zone/records are intentionally outside
  Terraform. Import existing resources into Terraform before switching owners.

The scripts reuse a unique exact-match zone. If duplicate same-name zones
exist, provide the intended zone ID explicitly. The record sync scripts verify
an explicitly supplied zone's name and public/private type.
`create-hosted-zones.sh` requires
`--yes` before any creation or delegation write.

## Credentials and requirements

Use normal AWS CLI credential resolution: environment credentials, shared
config/credentials files, IAM roles, IAM Identity Center (SSO), or web identity.
No script accepts or stores access keys. Use `aws sso login --profile NAME`
before passing `--profile NAME` when applicable.

Required tools: Bash 4.4+, AWS CLI v2, and `jq`. The public and private record
sync scripts also support macOS system Bash 3.2; other toolkit scripts still
require Bash 4.4+. Caddy generation that targets the live directory also
requires `caddy`, `systemctl`, permission to write the snippet, and permission
to reload the service.

Minimum AWS APIs:

- Zone creation: `route53:ListHostedZonesByName`, `route53:GetHostedZone`,
  `route53:CreateHostedZone`, `route53:ChangeResourceRecordSets`.
- Public record sync: `route53:GetHostedZone`, `route53:ListResourceRecordSets` and
  `route53:ChangeResourceRecordSets` for writes. Zone discovery additionally
  needs `route53:ListHostedZonesByName` unless a zone ID is supplied.
- Private record sync: the same Route53 permissions, plus
  `elasticloadbalancing:DescribeLoadBalancers` unless the NLB hosted-zone ID
  is supplied.

Scope IAM permissions to the intended hosted zones where AWS supports resource
level permissions. Run `aws sts get-caller-identity` first and verify the
account/profile before allowing writes.
The optional bastion SSM role grants `route53:ListHostedZones` and
`route53:ListHostedZonesByName` for zone discovery and record read access plus
CREATE/UPSERT access to the configured public and private zones, not DELETE.
Other zones need separate authorization. NLB discovery also needs
ELBv2 permissions unless the NLB hosted-zone ID is supplied.
When Terraform does not create a zone, its role policy uses the corresponding
`existing_public_hosted_zone_id` or `existing_private_hosted_zone_id`. Replace
the default placeholder with the actual existing zone ID to grant access; an
empty ID grants no record access for that zone. Terraform does not import or
modify the existing zone through this policy.

## Execution order

1. Create or identify the public and private zones and parent delegation.
2. Install CCF and obtain the bastion public IPv4 address and internal
   Traefik NLB DNS name.
3. Sync private ALIAS records to the NLB.
4. Sync public A records to the bastion and generate the Caddy snippet.
5. If AWC is installed, sync its core and Data Services records/snippets.
6. Verify public DNS, upstream reachability, and Caddy logs.

Dry runs still query AWS but never submit Route53 changes, write Caddy files, or
reload Caddy. The public and private CCF sync scripts print a final summary of
the desired records or Caddy routes, including during dry runs. Like the
`ccf_dns_prv.sh` and `ccf_dns_pub.sh` scripts, their default CCF record list is
app, api, hub, grafana, prometheus, eks-proxy, tekton, agent, and storybook.
Unlike those scripts, the sync scripts take deployment values as parameters
and verify upstream TLS by default; use
`--tls-insecure-skip-verify` only when explicitly necessary.

```mermaid
flowchart TD
    Owner{"Who owns these zones<br/>and records?"}
    Owner -->|Terraform| Terraform["Use Terraform; do not run scripts<br/>against managed records"]
    Owner -->|Scripts| Zones["Identify or create zones<br/>and parent delegation"]
    Zones --> Install["Install CCF; obtain bastion IP<br/>and internal NLB DNS"]
    Install --> Preview["Preview record and Caddy changes<br/>with dry-run"]
    Preview --> Review{"Review and authorize writes"}
    Review -->|approved| Private["Sync private aliases to NLB"]
    Private --> Public["Sync public records and<br/>generate Caddy snippets"]
    Public --> AWC["Optional AWC records and snippets"]
    AWC --> Verify["Verify DNS, upstream and logs"]
```

The diagram describes the script-owned path, not an automatic Terraform step.
Zone creation requires `--yes`; record sync writes when `--dry-run` is omitted.
Dry runs query AWS but do not write records, write Caddy files, or reload Caddy.

## Where to run each step

| Step | Where it can run |
|---|---|
| Hosted-zone discovery/creation and NS delegation | Any trusted workstation, CI runner, or administration host with AWS CLI credentials and Route53/VPC permissions |
| Public/private Route53 preview and writes | Any trusted AWS-authenticated host; direct network reachability to the NLB is not required |
| Caddy generation with a custom `--out-dir` | Any host with Bash; copy/review the generated snippets before deployment |
| Live Caddy generation, validation, and reload | The bastion or other server that actually runs Caddy, imports `CCF_CADDY_LIVE_DIR`, and permits snippet writes plus `caddy validate` and `systemctl reload caddy` |

For `all` mode, run on the Caddy host when using the live output directory.
Alternatively, run `route53` from an administration host and run `caddy`
separately on the bastion/Caddy host. AWS credentials are needed only for the
Route53 portion.

Live `caddy` and `all` runs validate the complete configuration and reload Caddy
exactly once after all snippets are written, so the changes become active
without stopping the service. Validation failure blocks the reload. Dry-run and
custom `--out-dir` generation intentionally do not reload anything; those files
must be reviewed, deployed to the imported live directory, and followed by a
successful validation and reload on the Caddy host.

## Examples

Preview zone creation:

```bash
scripts/ccf-dns/create-hosted-zones.sh \
  --zone-name CHILD.EXAMPLE.COM \
  --vpc-id vpc-0123456789abcdef0 \
  --vpc-region us-east-1 \
  --dry-run
```

Apply only after reviewing the resolved public parent and any reused zones:

```bash
scripts/ccf-dns/create-hosted-zones.sh \
  --zone-name CHILD.EXAMPLE.COM \
  --vpc-id vpc-0123456789abcdef0 \
  --vpc-region us-east-1 \
  --yes
```

Preview private records:

```bash
scripts/ccf-dns/sync-private-records.sh \
  --base-domain CHILD.EXAMPLE.COM \
  --prefix CCF_LABEL \
  --region us-east-1 \
  --nlb-dns INTERNAL_NLB_DNS \
  --dry-run
```

Preview public records and Caddy:

```bash
scripts/ccf-dns/sync-public-records.sh all \
  --base-domain CHILD.EXAMPLE.COM \
  --prefix CCF_LABEL \
  --bastion-ip BASTION_IPV4 \
  --nlb-dns INTERNAL_NLB_DNS \
  --dry-run
```

Preview the three AWC core records (`console`, `knox`, and `registry`) and their
single deterministic `awc.caddyfile`:

```bash
scripts/ccf-dns/sync-awc-core.sh all \
  --base-domain CHILD.EXAMPLE.COM \
  --prefix AWC_LABEL \
  --bastion-ip BASTION_IPV4 \
  --target AWC_ELB_OR_NLB_DNS \
  --dry-run
```

Preview AWC Data Services (DS) records and per-service snippets:

```bash
scripts/ccf-dns/sync-awc-data-services.sh all \
  --base-domain CHILD.EXAMPLE.COM \
  --prefix ENV_LABEL \
  --bastion-ip BASTION_IPV4 \
  --target cai=CAI_NLB_DNS \
  --target cde=CDE_NLB_DNS \
  --target cdf=CDF_NLB_DNS \
  --target cdv=CDV_NLB_DNS \
  --target cdx=CDX_NLB_DNS \
  --target cle=CLE_NLB_DNS \
  --target cos=COS_NLB_DNS \
  --target csa=CSA_NLB_DNS \
  --target csm=CSM_NLB_DNS \
  --target cwo=CWO_NLB_DNS \
  --dry-run
```

Here, **DS means Data Services**, not DNSSEC delegation signer records. The
workflow intentionally implements no DNSSEC DS-record behavior. Its inventory
is the legacy AWC set: 10 service groups and 29 public hostnames (CAI 3, CDE 3,
CDF 4, CDV 2, CDX 2, CLE 3, COS 2, CSA 2, CSM 6, CWO 2). Each service has one
required upstream mapping and one `awc-ds-<service>.caddyfile`. A live run
generates every snippet, validates the imported Caddy configuration once, and
reloads Caddy once.

Private aliases can include the same nested names by repeating full FQDNs:

```bash
scripts/ccf-dns/sync-private-records.sh \
  --base-domain CHILD.EXAMPLE.COM \
  --region us-east-1 \
  --nlb-dns INTERNAL_NLB_DNS \
  --fqdn console.AWC_LABEL.CHILD.EXAMPLE.COM \
  --fqdn nested.service.AWC_LABEL.CHILD.EXAMPLE.COM \
  --dry-run
```

Record sync scripts submit changes without a confirmation flag when
`--dry-run` is omitted; review a dry-run first. They still accept `--yes` for
backward compatibility. The zone creation script separately requires `--yes`.
The default Caddy output directory is
`/etc/caddy/Caddyfile.d`; when writing there, the script validates the main
configuration before `systemctl reload caddy`. Set these documented environment
variables only when the installation differs:

- `CCF_CADDY_LIVE_DIR`
- `CCF_CADDY_MAIN_CONFIG`
- `CCF_CADDY_SERVICE`

The main Caddyfile must import the generated snippets, for example:

```caddyfile
import Caddyfile.d/*.caddyfile
```

### Upstream TLS verification

By default, generated blocks verify upstream TLS and set `tls_server_name` to
the public service FQDN. If the internal NLB cannot present a certificate valid
for that name, correct its certificate/trust configuration.

The source scripts disabled verification. That behavior is available only with
`--tls-insecure-skip-verify`, which prints a warning and emits
`tls_insecure_skip_verify`. Use it only as a documented temporary exception:
it permits man-in-the-middle attacks between Caddy and the upstream.

Run each script with `--help` for all flags. Use repeated `--record LABEL`
arguments to replace the default CCF service label set. Use repeated
`--fqdn FQDN` arguments for nested public or private aliases.

## Optional external-dns values

[`external-dns-values.example.yaml`](external-dns-values.example.yaml) is a
sanitized AWC Helm-values fragment. Parameterize the domains, region, and
existing Secret reference, or preferably replace static credentials with
IRSA/workload identity. The example contains no credential values and defaults
to `policy: upsert-only`.

Setting external-dns to `policy: sync` allows it to delete records it owns when
their source objects disappear. Enable that policy only after confirming the
TXT ownership scope and accepting that deletion behavior. Do not let
external-dns and these scripts or Terraform own the same records.

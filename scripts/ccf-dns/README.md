# CCF DNS and Caddy toolkit

These scripts manage CCF Route53 zones/records and generate the bastion Caddy
snippet. They are manual operator tools and are not invoked by Terraform.

## Ownership boundary

Choose exactly one lifecycle owner for each hosted zone and record:

- **Terraform:** preferred for normal deployments. Do not run these scripts
  against zones or records managed by Terraform state.
- **Scripts:** use only when the zone/records are intentionally outside
  Terraform. Import existing resources into Terraform before switching owners.

The scripts reuse a unique exact-match zone. If duplicate same-name zones
exist, provide the intended zone ID explicitly. `create-hosted-zones.sh`
requires `--yes` before any creation or delegation write.

## Credentials and requirements

Use normal AWS CLI credential resolution: environment credentials, shared
config/credentials files, IAM roles, IAM Identity Center (SSO), or web identity.
No script accepts or stores access keys. Use `aws sso login --profile NAME`
before passing `--profile NAME` when applicable.

Required tools: Bash 4.4+, AWS CLI v2, and `jq`. Caddy generation that targets
the live directory also requires `caddy`, `systemctl`, permission to write the
snippet, and permission to reload the service.

Minimum AWS APIs:

- Zone creation: `route53:ListHostedZonesByName`, `route53:GetHostedZone`,
  `route53:CreateHostedZone`, `route53:ChangeResourceRecordSets`.
- Public record sync: `route53:ListHostedZonesByName`,
  `route53:GetHostedZone`, `route53:ListResourceRecordSets`,
  `route53:ChangeResourceRecordSets`.
- Private record sync: the same Route53 read/write APIs plus
  `elasticloadbalancing:DescribeLoadBalancers`.

Scope IAM permissions to the intended hosted zones where AWS supports resource
level permissions. Run `aws sts get-caller-identity` first and verify the
account/profile before allowing writes.

## Execution order

1. Create or identify the public and private zones and parent delegation.
2. Install CCF and obtain the bastion public IPv4 address and internal
   Traefik NLB DNS name.
3. Sync private ALIAS records to the NLB.
4. Sync public A records to the bastion and generate the Caddy snippet.
5. Verify public DNS, upstream reachability, and Caddy logs.

Dry runs still query AWS but never submit Route53 changes, write Caddy files, or
reload Caddy.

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

For a live write, add `--yes`. The default Caddy output directory is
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
`--fqdn FQDN` arguments for AWC and data-service names that are not simple
labels below `<prefix>.<base-domain>`. Run the command once per shared NLB,
using a distinct `--caddy-file`, when service groups have different upstreams.
This replaces the former hard-coded root-level CCF/AWC DNS scripts.

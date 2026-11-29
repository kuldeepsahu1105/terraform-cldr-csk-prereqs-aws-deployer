# Offline AWS cost reports (schema version 1)

`make cost-report` reads **existing local exports only**. It never initializes
Terraform, examines credentials, calls AWS, refreshes state, or provisions anything.
Python 3.9+ standard library is sufficient; no cloud permissions are needed to run
the reporter. Saved Terraform JSON can contain secrets. Keep all input files and
reports private; the command writes reports with mode `0600`.

## Table of contents

- [Exact commands and artifacts](#exact-commands-and-artifacts)
- [Scenario keys](#scenario-keys-cost-inputscoetest-configjson)
- [Recorded pricing envelope](#recorded-pricing-envelope)
- [Recorded billed-cost envelope](#recorded-billed-cost-envelope)
- [JSON/CSV/TXT interface and reconciliation](#jsoncsvtxt-interface-and-reconciliation)
- [Compatibility and limits](#compatibility-and-limits)

## Exact commands and artifacts

From this repository, using a saved Terraform plan/state JSON and previously
recorded provider exports:

```bash
mkdir -p cost-inputs
chmod 700 cost-inputs
# Place existing exports at the paths below. Do not copy test prices into production.
cp tests/fixtures/cost/config.json cost-inputs/coetest-config.json
vi cost-inputs/coetest-config.json
vi cost-inputs/coetest-prices.json   # inspect wrapper metadata, do not alter provider prices
vi cost-inputs/coetest-billing.json  # inspect exact request/scope, do not alter returned amounts
# In vi: i to edit; Esc :wq Enter to save; Esc :q! Enter to discard.

make cost-report PREFIX=coetest \
  INVENTORY=cost-inputs/coetest-inventory.json \
  PRICES=cost-inputs/coetest-prices.json \
  COST_CONFIG=cost-inputs/coetest-config.json \
  BILLING=cost-inputs/coetest-billing.json
```

Omit `BILLING` when access or data is absent: actuals become **unavailable**, not
zero. No new cloud collection is required or performed. `INVENTORY` must contain
`terraform show -json` output from an existing plan or state, **not** `terraform
output -json` or the installer prerequisites bundle. For a previously saved
binary plan, `terraform show -json saved.tfplan > cost-inputs/coetest-inventory.json`
converts it locally (requires locally installed provider schemas; do not run
`plan`, `refresh` or `apply` just to generate a cost report). A supplied plan
describes its final planned resources, not transient replacement overlap.

The target produces `<prefix>-cost-report-v1.txt`, `.json`, and `.csv` in the
repository root. These do not overwrite Terraform's legacy `<prefix>-cost-report.txt`
or change `cost_report_file` / `csk_prereqs_json_file`. All generated reports and
`cost-inputs/` are gitignored. Do not hand-edit generated reports.

Direct CLI equivalent:

```bash
python3 scripts/cost_report.py \
  --inventory cost-inputs/coetest-inventory.json \
  --prices cost-inputs/coetest-prices.json \
  --config cost-inputs/coetest-config.json \
  --billing cost-inputs/coetest-billing.json \
  --output coetest-cost-report-v1
make test-cost-report
```

Invalid evidence exits `2` and reports the error to stderr. Existing reports
remain potentially stale after a failed command; **only consume artifacts after
a successful exit**. All content is validated/rendered before writing; each
artifact is atomically replaced, but the three replacements are not a filesystem
transaction. Compare the JSON metadata/input hashes when retaining snapshots.

## Scenario keys (`cost-inputs/coetest-config.json`)

See `tests/fixtures/cost/config.json` for the complete input shape. Fixtures are
**synthetic, offline AWS-response-shaped examples**, with invented `TEST-*` SKUs
and a dummy account; they are not current quotes or real billed charges.

| Key | Meaning |
|---|---|
| `schema_version` | Integer `1` |
| `account_id` | Twelve-digit account owning this inventory, operator-declared |
| `region` | AWS region owning this inventory (not the pricing API endpoint) |
| `currency` | One ISO-style uppercase three-letter currency for estimates |
| `period.start`, `period.end` | Inclusive/exclusive ISO timestamps with timezone; real elapsed hours, no implicit 730-hour month |
| `monthly_hours` | Explicit positive decimal string for GB-Mo conversion (e.g. `"730"`); a modeling assumption, not invoice proration |
| `price_bindings` | Charge key -> `{ "sku": "...", "rate_code": "..." }` selected from supplied AWS prices |
| `usage` | Terraform resource address -> usage object; no wildcard/shared quantity replication |

Usage keys are `nat_gb` (total GB through that single NAT in the estimate
period), `standard_gb` (average Standard-class GB held by that single S3
bucket/EFS filesystem throughout the period), and `account_zone_count`
(confirmed account hosted-zone count for a Route53 zone's tier). Values must be
nonnegative decimal numbers/strings; **absent means unknown, explicit `"0"` is a
declared zero-usage assumption**. Unused keys/addresses are errors. Legacy
`cost_assumed_*` Terraform variables are not silently imported.

The bastion's actual `instance_type`, inline root/extra EBS sizes and types,
public-IP flag, NAT gateways, their secondary EIP counts, standalone gp3 volumes,
buckets, EFS filesystems and zones come from managed resources, including child
modules. The module's bastion is Linux/shared tenancy; other EC2 addresses remain
unknown rather than assuming a platform. Unknown planned attributes stay unknown.
NAT and IPv4 quantities are resource counts multiplied by elapsed hours.
EBS and storage quantities are GB multiplied by elapsed hours / `monthly_hours`.
No sample 20 GB volume or single-NAT count is substituted for missing inventory.

Public NAT IPv4 is counted at the NAT, not again at its associated EIP. An EIP
linked to a managed EC2 instance by a known allocation and instance ID is
counted at the instance when its public address is modeled. Planned or other
unproven standalone EIP ownership remains excluded/unknown. Duplicate addresses,
duplicate type/ID resources and inline/standalone representations of one EBS
volume are rejected. Shared infrastructure outside this inventory is not added.
Keep one account and region per inventory; Terraform's show format does not
always expose provider alias account/region, so the report labels these as
operator declarations, **not cloud-verified identities**. Cross-account parent
DNS records are no-direct-charge ancillary resources; this does not import the
parent account's hosted-zone bill.

## Recorded pricing envelope

`cost-inputs/coetest-prices.json` contains:

```json
{
  "schema_version": 1,
  "source": "aws-pricing:GetProducts",
  "collected_at": "2026-01-01T00:00:00Z",
  "responses": [{"PriceList": []}]
}
```

Populate `PriceList` with the **unaltered** AWS `GetProducts` product documents
(JSON strings as returned by AWS, or decoded objects). The fixture shows complete
products, OnDemand terms and price dimensions. Multiple fully consumed responses
may be supplied; duplicate SKUs and nonempty `NextToken` are rejected. No live
collector is implemented. Someone separately recording exports needs
`pricing:GetProducts` (AWS Pricing endpoint `us-east-1`) and must retain provenance;
this command neither grants permissions nor uses them.

The reporter verifies service code, usage type, product attributes (Linux/shared
EC2 and gp3, Standard S3/EFS), region, SKU, rate code, effective date, first-tier
range, unit and currency. A missing binding yields unknown; a binding to a wrong
or absent SKU is an error. Rates cannot be negative, non-finite, conditional, or
effective after the estimate start. Finite/account-wide tiers are not extrapolated:
those lines remain unknown, except Route53's first 25 zones when account count is
explicit and the period is one whole UTC calendar month. S3 tiered prices thus
usually remain unknown; this is intentional, not an unbounded first-tier quote.

Supported bindings:

| Charge key | Service / unit |
|---|---|
| `ec2:<instance_type>` | AmazonEC2 / Hrs |
| `ebs:gp3` | AmazonEC2 / GB-Mo |
| `nat:hours`, `nat:gb` | AmazonEC2 / Hrs, GB |
| `ipv4:hours` | AmazonVPC / Hrs (in-use address) |
| `efs:standard` | AmazonEFS / GB-Mo |
| `s3:standard` | AmazonS3 / GB-Mo |
| `route53:zone` | AmazonRoute53 / HostedZone (global price) |

Each priced line records `price.source`, `region`, `sku`, `rate_code`, `unit`,
`currency`, decimal `rate`, `as_of` (provider effective date) and `collected_at`.
This validates export structure and selection, **not AWS authenticity/signatures
or current availability of a historical price**.

## Recorded billed-cost envelope

`cost-inputs/coetest-billing.json` wraps a recorded Cost Explorer request and
response. See `tests/fixtures/cost/billing.json` for the full shape:

```json
{
  "schema_version": 1,
  "source": "aws-ce:GetCostAndUsage",
  "collected_at": "2026-02-02T00:00:00Z",
  "request": {
    "TimePeriod": {"Start": "2026-01-01", "End": "2026-02-01"},
    "Granularity": "MONTHLY",
    "Metrics": ["AmortizedCost"],
    "Filter": {},
    "GroupBy": []
  },
  "response": {
    "ResultsByTime": [{
      "TimePeriod": {"Start": "2026-01-01", "End": "2026-02-01"},
      "Estimated": false,
      "Total": {"AmortizedCost": {"Amount": "12.345", "Unit": "USD"}},
      "Groups": []
    }]
  }
}
```

Record the **exact** request, including filters: `{}` means account-wide, not
deployment-scoped. Someone separately recording data needs `ce:GetCostAndUsage`,
billing account visibility and activated cost-allocation tags when filtering by
tags. Preserve `LINKED_ACCOUNT`, tag filters, GroupBy and response `Estimated`.
Exactly one of `AmortizedCost`, `UnblendedCost`, `NetAmortizedCost`,
`NetUnblendedCost` is accepted; metrics are not mixed. UTC date periods must be
contiguous, nonoverlapping and cover the requested exclusive interval.
Missing/empty/partial data are unavailable, not zero; incomplete response lines
are withheld from the billed-cost table, with `observed_line_count` retained.
Nonempty
`NextPageToken` is rejected, not silently truncated. Grouped responses sum
groups **instead of** totals; duplicate group keys and mixed currencies fail.
Credits/refunds retain negative values. Freshness is recorded as collection
timestamp and age in hours; `Estimated=true` warns that the source is not final.
This is a provider-returned metric subtotal, **not a guaranteed finalized invoice**
or resource-level attribution to the Terraform inventory.

For denied access, record an unavailable envelope rather than inventing a bill:

```json
{
  "schema_version": 1,
  "source": "aws-ce:GetCostAndUsage",
  "collected_at": "2026-02-02T00:00:00Z",
  "status": "unavailable",
  "reason": "AccessDenied when the operator attempted the separate export"
}
```

## JSON/CSV/TXT interface and reconciliation

JSON top-level keys: `schema_version`, `metadata`, `resources`, `estimates`,
`actuals`, `coverage`, `warnings`. Money/quantities/rates are decimal strings or
`null`, never binary floats. `metadata` records generation time, account, region,
inventory planned/deployed status and SHA256 input hashes. `resources` exposes
provider/account_id/region/resource_id/address and a canonical `identity`;
when a planned resource has no provider ID, the identity uses its Terraform address.
`estimates.resources` are charge lines referencing the resource address.

`resources[].details` records node role/type/count (count is **not** usage hours),
vCPU and RAM GiB only when present in the matched AWS pricing product, and its
hardware source SKU (advertised instance capacity). Explicit Terraform CPU
core/thread options override vCPU, labeled `vcpu_source=terraform-show/cpu_options`.
Disk entries retain evidenced type, GB, IOPS, throughput
MiB/s and volume ID from Terraform. Missing specs/default performance settings
remain `null`, not inferred from a familiar instance/disk name. Network details
retain NAT/endpoint/LB resource counts and evidenced public IPv4 counts; unsupported
LB/endpoint cost meters stay unknown. Storage details label explicit average-GB
assumptions separately from provider inventory.

`estimates.groups` rolls up leaf lines by charge dimension, unit, role and
instance type, with `resource_count`, total period usage `quantity`,
`priced_subtotal`, coverage `complete`, source `line_ids`, and
`per_resource_amount` only when all included resources have the same known
charge. For EC2 this is the per-node compute price; disk/network charges remain
separate dimensions so nothing is hidden or added twice. Summing group priced
subtotals equals the estimate's priced subtotal, not an additional charge.

`estimates.priced_subtotal` sums **rounded line amounts** using Decimal
ROUND_HALF_UP to cents; `amount_exact` and `priced_subtotal_exact` retain
unrounded calculations (50-digit working precision). `complete_total` remains
`null` because exclusions remain. Coverage counts priced/unknown charge lines,
not percentage of spend. Known no-direct-charge ancillary resources are
identified separately; unknown costs never turn into free resources.

CSV has `inventory` rows (`resource_details` JSON), `estimate` leaf rows,
`estimate_group` rollups with distinct `resource_count`/usage `quantity` and
`per_resource_amount`, `actual` leaf rows, `estimate_subtotal` and
`actual_subtotal`. Sum nonempty amounts **within one leaf section only**, never
the rollup/subtotal rows or both estimate/actual sections. TXT shows inventory
and group tables (usage displayed to six decimals, full precision in JSON/CSV)
plus the same line
amounts/subtotals and provenance, exclusions, assumptions, actual metric,
account/tag filters, collection time and periods. Estimate and actual currency
and period are independent scopes: **there is no combined total or comparison
that silently aligns incompatible currencies/periods**.

For downstream E2E evidence import, map `resources.identity` as resource ID,
`account_id` to `account`, `resource_id` as the native ID, and mark
`introduced_layer=prereqs`, `consumers=["prereqs"]`; no allocation is inferred.
Map each estimate line to a meter with `quantity` already expressed as **total
period usage units**, not instance count. Its `price` maps to rate `amount=rate`,
`effective_at=as_of`, `retrieved_at=collected_at`, plus source/SKU/unit/currency/region.
Join by resource address; unpriced meters have no rate. Do **not** import
report subtotals as resources or treat aggregate Cost Explorer groups as
resource meters. This report is not itself the E2E evidence-envelope schema.

## Compatibility and limits

The installer prerequisites JSON and existing Terraform output paths/flags are
unchanged. The legacy TXT now explicitly says **deprecated, incomplete assumed
subtotal**. `cost_use_dynamic_pricing` retains its original **true** default
(including the sample) for deployment compatibility. Set it to `false` or disable
`write_cost_report` to prevent the pre-existing live pricing lookup during
plan/apply; the new offline reporter never invokes it. Legacy lookup
failures retain fallback behavior for deployment compatibility, with explicit
stderr warnings and an incomplete/unverified report banner. Those fallbacks
are never used by v1. The
deprecated `cost_pricing_region` input is accepted but ignored; static constants
are labeled unverified us-east-1, never relabeled as another region.

The legacy shell lookup is not the audited v1 provenance source. Do not use its
output to claim a complete/accurate total. V1 does not provision resources or
add a live collection path.

Unmodeled: endpoints, load balancers/LCUs, other EC2 platforms, non-gp3 EBS,
CPU credits, EBS performance/snapshots, S3 requests/tiers, DNS queries,
EFS throughput/IA, transfers, tax, support and discounts; unsupported resources
remain unknown. There are no endpoint/LB resources in this module. Resource
creation/deletion timing, account-wide tier consumption, inventory region aliases
and billing-export provenance require operator evidence and are not guessed.

#!/usr/bin/env python3
"""Offline AWS cost reports. Never invokes Terraform, AWS, or a network client."""

import argparse
import csv
import hashlib
import io
import json
import os
import re
import sys
import tempfile
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP, localcontext
from pathlib import Path


class ReportError(ValueError):
    """Invalid or ambiguous evidence; do not publish a success-shaped report."""


def require(condition, message):
    if not condition:
        raise ReportError(message)


def decimal(value, name, negative=False):
    require(not isinstance(value, bool) and value is not None, f"{name}: number required")
    try:
        result = Decimal(str(value))
    except InvalidOperation as exc:
        raise ReportError(f"{name}: invalid decimal") from exc
    require(result.is_finite() and (negative or result >= 0), f"{name}: invalid amount")
    return result


def stamp(value):
    require(isinstance(value, str), "timestamp must be an ISO-8601 string")
    try:
        result = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError as exc:
        raise ReportError(f"invalid timestamp: {value}") from exc
    require(result.tzinfo is not None, "timestamps require timezone")
    return result.astimezone(timezone.utc)


def period(value):
    start, end = stamp(value["start"]), stamp(value["end"])
    require(start < end, "period start must precede exclusive end")
    return start, end


def money(value):
    return format(value.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP), ".2f")


def number(value):
    return format(value, "f")


def display_quantity(value):
    if value is None:
        return "unknown"
    rendered = format(Decimal(value), ".6f").rstrip("0").rstrip(".")
    return "<0.000001" if rendered == "0" and Decimal(value) != 0 else rendered


def load(path):
    def unique(pairs):
        result = {}
        for key, value in pairs:
            require(key not in result, f"duplicate JSON key: {key}")
            result[key] = value
        return result

    return json.loads(Path(path).read_text(), parse_float=Decimal, object_pairs_hook=unique)


def flatten(module):
    yield from module.get("resources", [])
    for child in module.get("child_modules", []):
        yield from flatten(child)


def address_matches(address, resource_address):
    return address == resource_address or address.endswith("." + resource_address)


# Only resources with no direct AWS charge. Related usage is handled separately.
FREE_TYPES = {
    "aws_vpc", "aws_subnet", "aws_internet_gateway", "aws_route_table",
    "aws_route_table_association", "aws_route", "aws_security_group",
    "aws_security_group_rule", "aws_vpc_security_group_ingress_rule",
    "aws_vpc_security_group_egress_rule", "aws_key_pair", "aws_iam_user",
    "aws_iam_access_key", "aws_iam_policy", "aws_iam_user_policy",
    "aws_iam_user_policy_attachment", "aws_iam_role", "aws_iam_role_policy",
    "aws_iam_role_policy_attachment", "aws_iam_instance_profile", "aws_efs_mount_target",
    "aws_s3_bucket_versioning", "aws_s3_bucket_server_side_encryption_configuration",
    "aws_s3_bucket_public_access_block", "aws_s3_bucket_lifecycle_configuration", "aws_eip_association",
    "aws_route53_record", "aws_acm_certificate_validation",
}

EXCLUSIONS = [
    "Traffic, requests, DNS queries, CPU credits, snapshots, optional EBS performance, "
    "EFS throughput/IA, storage tiers, logging, tax, support and discounts unless explicitly modeled.",
    "Downstream and shared resources outside the supplied inventory; no whole-account total.",
    "Endpoint/LB usage and unsupported resource types remain unknown, not zero.",
]


def inventory(document):
    require(isinstance(document.get("format_version"), str)
            and re.fullmatch(r"1\.\d+", document["format_version"]) is not None,
            "Terraform show JSON format_version 1.x required")
    planned = "planned_values" in document
    require(not document.get("errored", False), "errored Terraform plan")
    require(document.get("complete", True) is not False, "incomplete/deferred Terraform plan")
    require(not document.get("deferred_changes"), "deferred resource changes are not supported")
    root = document.get("planned_values" if planned else "values", {}).get("root_module")
    require(isinstance(root, dict), "Terraform show root_module missing")
    resources, addresses, identities = [], set(), set()
    for item in flatten(root):
        if item.get("mode") == "data" or not item["type"].startswith("aws_"):
            continue
        require(item.get("provider_name") == "registry.terraform.io/hashicorp/aws",
                "inventory must use the verified HashiCorp AWS provider")
        address = item["address"]
        require(address not in addresses, f"duplicate resource address: {address}")
        addresses.add(address)
        values = item.get("values", {})
        require(isinstance(values, dict), f"{address}: values must be an object")
        identity = values.get("id")
        if identity:
            key = (item["type"], identity)
            require(key not in identities, f"duplicate/shared resource identity: {identity}")
            identities.add(key)
        resources.append({"address": address, "type": item["type"], "id": identity,
                          "provider": "aws", "values": values})
    require(resources, "no managed AWS resources in inventory")
    # Standalone and inline EBS representations must not bill the same volume twice.
    volumes = {r["id"] for r in resources if r["type"] == "aws_ebs_volume" and r["id"]}
    ips, allocations = set(), set()
    for resource in resources:
        if resource["type"] == "aws_instance":
            for block in ("root_block_device", "ebs_block_device"):
                for volume in resource["values"].get(block) or []:
                    identity = volume.get("volume_id")
                    if identity:
                        require(identity not in volumes,
                                "EBS volume duplicated inline or represented inline and standalone")
                        volumes.add(identity)
            ip = resource["values"].get("public_ip")
            if ip:
                require(ip not in ips, "public IPv4 duplicated across instances")
                ips.add(ip)
        if resource["type"] == "aws_nat_gateway":
            value = resource["values"]
            for allocation in [value.get("allocation_id")] + (value.get("secondary_allocation_ids") or []):
                if allocation:
                    require(allocation not in allocations, "EIP allocation duplicated across NAT gateways")
                    allocations.add(allocation)
    for resource in resources:
        if resource["type"] == "aws_eip" and resource["id"] in allocations:
            require(resource["values"].get("public_ip") not in ips,
                    "public IPv4 shared between NAT and EC2")
    return resources, "planned" if planned else "deployed"


def expected_price(key):
    """Service, unit, usage type and product attributes for supported charge dimensions."""
    if key.startswith("ec2:"):
        instance = key.split(":", 1)[1]
        return ("AmazonEC2", "Hrs", rf"(?:^|-)BoxUsage:{re.escape(instance)}$",
                {"instanceType": instance, "operatingSystem": "Linux", "tenancy": "Shared",
                 "preInstalledSw": "NA", "capacitystatus": "Used"})
    return {
        "nat:hours": ("AmazonEC2", "Hrs", r"(?:^|-)NatGateway-Hours$", {}),
        "nat:gb": ("AmazonEC2", "GB", r"(?:^|-)NatGateway-Bytes$", {}),
        "ipv4:hours": ("AmazonVPC", "Hrs", r"(?:^|-)PublicIPv4:InUseAddress$", {}),
        "ebs:gp3": ("AmazonEC2", "GB-Mo", r"(?:^|:)VolumeUsage\.gp3$", {"volumeApiName": "gp3"}),
        "s3:standard": ("AmazonS3", "GB-Mo", r"(?:^|-)TimedStorage-ByteHrs$", {"volumeType": "Standard"}),
        "efs:standard": ("AmazonEFS", "GB-Mo", r"(?:^|-)TimedStorage-ByteHrs$", {"storageClass": "General Purpose"}),
        "route53:zone": ("AmazonRoute53", "HostedZone", r"^HostedZone$", {}),
    }.get(key)


def prices(document, config, now):
    require(type(document.get("schema_version")) is int and document["schema_version"] == 1,
            "unsupported pricing export version")
    require(document.get("source") == "aws-pricing:GetProducts", "unsupported price source")
    require(stamp(document["collected_at"]) <= now,
            "pricing collection timestamp is in the future")
    require(isinstance(document.get("responses"), list), "pricing responses must be an array")
    catalog = {}
    for response in document["responses"]:
        require(not response.get("NextToken"), "pricing export has an unconsumed NextToken")
        require(isinstance(response.get("PriceList"), list), "PriceList must be an array")
        for raw in response["PriceList"]:
            product = json.loads(raw, parse_float=Decimal) if isinstance(raw, str) else raw
            sku = product["product"]["sku"]
            require(sku not in catalog, f"duplicate pricing SKU: {sku}")
            catalog[sku] = product
    result = {}
    for key, binding in config.get("price_bindings", {}).items():
        expected = expected_price(key)
        require(expected is not None, f"unsupported price binding: {key}")
        sku, code = binding["sku"], binding["rate_code"]
        require(sku in catalog, f"bound SKU absent from export: {sku}")
        product = catalog[sku]
        attrs = product["product"]["attributes"]
        service, unit, usage, attributes = expected
        require(product["serviceCode"] == service, f"{key}: wrong price service")
        require(re.search(usage, attrs.get("usagetype", "")), f"{key}: wrong usage type")
        require(all(attrs.get(k) == v for k, v in attributes.items()), f"{key}: wrong product attributes")
        price_region = attrs.get("regionCode")
        if key == "route53:zone":
            require(price_region in (None, "", "global"), "Route53 price must be global")
            price_region = "global"
        else:
            require(price_region == config["region"], f"{key}: price region mismatch")
        matches = []
        for term in product["terms"]["OnDemand"].values():
            require(term["sku"] == sku, f"{key}: term SKU mismatch")
            for dimension in term["priceDimensions"].values():
                if dimension["rateCode"] == code:
                    matches.append((term, dimension))
        require(len(matches) == 1, f"{key}: rate code absent or ambiguous")
        term, dimension = matches[0]
        require(dimension["unit"] == unit, f"{key}: unit mismatch")
        require(not dimension.get("appliesTo"), f"{key}: conditional price not supported")
        require(decimal(dimension["beginRange"], "beginRange") == 0,
                f"{key}: only first-tier rates supported")
        effective = stamp(term["effectiveDate"])
        require(effective <= period(config["period"])[0], f"{key}: price effective after period start")
        require(effective <= stamp(document["collected_at"]), f"{key}: price effective after collection")
        rate = decimal(dimension["pricePerUnit"][config["currency"]], "rate")
        end_range = dimension["endRange"]
        limit = None if end_range == "Inf" else decimal(end_range, "endRange")
        require(limit is None or limit > 0, f"{key}: empty price range")
        result[key] = {
            "source": document["source"], "collected_at": document["collected_at"],
            "as_of": term["effectiveDate"], "region": price_region, "sku": sku,
            "rate_code": code, "unit": unit, "currency": config["currency"],
            "rate": number(rate), "end_range": number(limit) if limit is not None else None,
        }
        if key.startswith("ec2:"):
            vcpu = attrs.get("vcpu")
            memory = attrs.get("memory", "").replace(",", "")
            memory_match = re.fullmatch(r"(\d+(?:\.\d+)?) GiB", memory)
            result[key]["hardware"] = {
                "vcpu": number(decimal(vcpu, "price vcpu")) if vcpu is not None else None,
                "memory_gib": memory_match[1] if memory_match else None,
                "source": f"{document['source']}/{sku}",
            }
    return result


def resource_details(resource, catalog, config):
    value, kind = resource["values"], resource["type"]
    details = {"source": "terraform-show", "role": (value.get("tags") or {}).get("Role"),
               "instance_type": None, "instance_count": None, "vcpu": None,
               "memory_gib": None, "hardware_source": None, "disks": [], "network": None}
    if kind == "aws_instance":
        details["instance_type"], details["instance_count"] = value.get("instance_type"), 1
        if address_matches(resource["address"], "aws_instance.bastion[0]"):
            details["role"] = details["role"] or "bastion"
        hardware = catalog.get(f"ec2:{value.get('instance_type')}", {}).get("hardware", {})
        details.update(vcpu=hardware.get("vcpu"), memory_gib=hardware.get("memory_gib"),
                       hardware_source=hardware.get("source"))
        cpu_options = value.get("cpu_options") or []
        if len(cpu_options) == 1:
            cores, threads = cpu_options[0].get("core_count"), cpu_options[0].get("threads_per_core")
            if cores is not None and threads is not None:
                details["vcpu"] = number(decimal(cores, "CPU cores") * decimal(threads, "CPU threads"))
                details["vcpu_source"] = "terraform-show/cpu_options"
        for block in ("root_block_device", "ebs_block_device"):
            for index, volume in enumerate(value.get(block) or []):
                details["disks"].append({
                    "kind": block, "index": index, "resource_id": volume.get("volume_id"),
                    "type": volume.get("volume_type"),
                    "size_gb": str(volume["volume_size"]) if volume.get("volume_size") is not None else None,
                    "iops": str(volume["iops"]) if volume.get("iops") is not None else None,
                    "throughput_mibps": str(volume["throughput"]) if volume.get("throughput") is not None else None,
                })
        details["network"] = {"public_ipv4_count": 1 if value.get("associate_public_ip_address") is True
                              or value.get("public_ip") else (
                                  0 if value.get("associate_public_ip_address") is False else None)}
    elif kind == "aws_ebs_volume":
        details["disks"] = [{
            "kind": "standalone", "resource_id": resource["id"], "type": value.get("type"),
            "size_gb": str(value["size"]) if value.get("size") is not None else None,
            "iops": str(value["iops"]) if value.get("iops") is not None else None,
            "throughput_mibps": str(value["throughput"]) if value.get("throughput") is not None else None,
        }]
    elif kind == "aws_nat_gateway":
        secondary = value.get("secondary_allocation_ids")
        ipv4 = (1 + len(secondary) if isinstance(secondary, list) else None) \
            if value.get("connectivity_type") == "public" else (
                0 if value.get("connectivity_type") == "private" else None)
        details["network"] = {"nat_gateway_count": 1, "connectivity_type": value.get("connectivity_type"),
                              "public_ipv4_count": ipv4}
    elif kind in ("aws_eip", "aws_vpc_endpoint", "aws_lb", "aws_elb"):
        details["network"] = {"resource_count": 1, "public_ipv4_count": None,
                              "type": value.get("vpc_endpoint_type") or value.get("load_balancer_type")}
    if kind in ("aws_s3_bucket", "aws_efs_file_system"):
        details["average_standard_gb"] = config.get("usage", {}).get(resource["address"], {}).get("standard_gb")
        if details["average_standard_gb"] is not None:
            details["average_standard_gb"] = number(decimal(details["average_standard_gb"], "standard_gb"))
        details["storage_source"] = "explicit scenario assumption"
    return details


def estimate_groups(rows, resources):
    by_address = {r["address"]: r for r in resources}
    groups = {}
    for row in rows:
        detail = by_address[row["resource"]]["details"]
        key = (row["component"], row["unit"], detail["role"], detail["instance_type"])
        groups.setdefault(key, []).append(row)
    result = []
    for (component, unit, role, instance), lines in groups.items():
        per_resource = {}
        for row in lines:
            per_resource.setdefault(row["resource"], []).append(row)
        complete = all(row["status"] == "priced" for row in lines)
        resource_amounts = [
            sum((Decimal(r["amount"]) for r in values), Decimal(0))
            for values in per_resource.values()
        ] if complete else []
        uniform = complete and len(set(resource_amounts)) == 1
        result.append({
            "component": component, "unit": unit, "role": role, "instance_type": instance,
            "resource_count": len(per_resource), "line_count": len(lines),
            "quantity": number(sum((Decimal(r["quantity"]) for r in lines), Decimal(0)))
            if all(r["quantity"] is not None for r in lines) else None,
            "currency": resources[0]["currency"], "complete": complete,
            "priced_subtotal": money(sum((Decimal(r["amount"]) for r in lines if r["amount"] is not None), Decimal(0))),
            "per_resource_amount": money(resource_amounts[0]) if uniform else None,
            "line_ids": [r["id"] for r in lines],
        })
    return result


def estimate(resources, catalog, config):
    start, end = period(config["period"])
    delta = end - start
    hours = Decimal(delta.days * 86400 + delta.seconds) / Decimal(3600)
    require(not delta.microseconds, "estimate period must use whole seconds")
    monthly_hours = decimal(config["monthly_hours"], "monthly_hours")
    require(monthly_hours > 0, "monthly_hours must be positive")
    usage = config.get("usage", {})
    require(isinstance(usage, dict), "usage must be an object")
    require(all(isinstance(v, dict) for v in usage.values()), "resource usage must be an object")
    known_addresses = {r["address"] for r in resources}
    require(set(usage) <= known_addresses, "usage references resource outside inventory")
    rows, consumed = [], set()

    def add(resource, key, quantity, assumption, reason=None):
        address = resource["address"]
        if quantity is not None:
            quantity = decimal(quantity, f"{address}/{key}")
        price = catalog.get(key)
        status = "unknown"
        if reason is None:
            if quantity is None:
                reason = "usage or planned attribute unknown"
            elif price is None:
                reason = "provider price not supplied"
            elif price["end_range"] is not None and key != "route53:zone":
                reason = "bounded/account-wide tier pricing not supported"
            else:
                status = "priced"
        amount = quantity * Decimal(price["rate"]) if status == "priced" else None
        rows.append({"id": f"{address}/{key}", "resource": address, "component": key,
                     "quantity": number(quantity) if quantity is not None else None,
                     "unit": price["unit"] if price else (expected_price(key) or ("", "", ""))[1],
                     "assumption": assumption, "status": status, "reason": reason,
                     "price": price, "amount_exact": number(amount) if amount is not None else None,
                     "amount": money(amount) if amount is not None else None})

    def supplied(resource, key):
        address = resource["address"]
        if key in usage.get(address, {}):
            consumed.add((address, key))
            return decimal(usage[address][key], f"usage/{address}/{key}")
        return None

    for resource in resources:
        kind, value = resource["type"], resource["values"]
        resource["status"] = "modeled"
        if kind in FREE_TYPES:
            resource["status"] = "no_direct_charge"
        elif kind == "aws_instance":
            instance = value.get("instance_type")
            # The module's bastion is explicitly Linux, shared tenancy. Other EC2 needs evidence.
            supported = (address_matches(resource["address"], "aws_instance.bastion[0]")
                         and value.get("tenancy") == "default"
                         and value.get("instance_lifecycle") in (None, ""))
            add(resource, f"ec2:{instance}", hours, "Linux on-demand, running for entire period",
                None if supported and instance else "unsupported EC2 platform/tenancy or unknown instance type")
            for block in ("root_block_device", "ebs_block_device"):
                blocks = value.get(block)
                if block == "root_block_device" and not blocks:
                    add(resource, "ebs:gp3", None, "root block device unknown")
                for index, volume in enumerate(blocks or []):
                    size = volume.get("volume_size")
                    # Distinct components retain identity even with multiple gp3 volumes.
                    before = len(rows)
                    add(resource, "ebs:gp3",
                        decimal(size, "volume_size") * hours / monthly_hours if size is not None else None,
                        f"{block}[{index}] GB prorated using monthly_hours",
                        None if volume.get("volume_type") == "gp3" else "unsupported/unknown EBS type")
                    rows[before]["id"] += f"/{block}/{index}"
            if value.get("associate_public_ip_address") is True or value.get("public_ip"):
                add(resource, "ipv4:hours", hours, "one public address for whole period")
            elif value.get("associate_public_ip_address") is not False:
                add(resource, "ipv4:hours", None, "public IP allocation unknown")
        elif kind == "aws_ebs_volume":
            size = value.get("size")
            add(resource, "ebs:gp3", decimal(size, "size") * hours / monthly_hours if size is not None else None,
                "GB prorated using monthly_hours",
                None if value.get("type") == "gp3" else "unsupported/unknown EBS type")
        elif kind == "aws_nat_gateway":
            add(resource, "nat:hours", hours, "one gateway for whole period")
            add(resource, "nat:gb", supplied(resource, "nat_gb"), "explicit period traffic GB across this NAT only")
            if value.get("connectivity_type") == "public":
                secondary = value.get("secondary_allocation_ids")
                count = 1 + len(secondary) if isinstance(secondary, list) else None
                add(resource, "ipv4:hours", hours * count if count is not None else None,
                    "public NAT primary plus known secondary EIPs for whole period")
            elif value.get("connectivity_type") != "private":
                add(resource, "ipv4:hours", None, "NAT connectivity type unknown")
        elif kind == "aws_eip":
            # NAT/public EC2 IPv4 is already modeled at its owner.
            owners = [
                r for r in resources if r["type"] == "aws_nat_gateway" and value.get("id")
                and value["id"] in ([r["values"].get("allocation_id")]
                                    + (r["values"].get("secondary_allocation_ids") or []))
            ]
            if owners:
                resource["status"] = "included_at_owner"
                resource["owner"] = owners[0]["address"]
            else:
                associations = [
                    r for r in resources if r["type"] == "aws_eip_association" and value.get("id")
                    and r["values"].get("allocation_id") == value["id"]
                    and r["values"].get("instance_id")
                ]
                instances = [
                    r for r in resources if r["type"] == "aws_instance" and r["id"]
                    and len(associations) == 1
                    and r["id"] == associations[0]["values"]["instance_id"]
                    and (r["values"].get("associate_public_ip_address") is True
                         or r["values"].get("public_ip"))
                    and (not value.get("public_ip") or not r["values"].get("public_ip")
                         or value["public_ip"] == r["values"]["public_ip"])
                ]
                if len(instances) == 1:
                    resource["status"] = "included_at_owner"
                    resource["owner"] = instances[0]["address"]
                else:
                    add(resource, "ipv4:hours", None, "EIP ownership/in-use state unproven",
                        "standalone EIP may overlap EC2 address or use a different price dimension")
        elif kind == "aws_route53_zone":
            zones = supplied(resource, "account_zone_count")
            full_month = (start.day == 1 and start.hour == start.minute == start.second == start.microsecond == 0
                          and end.day == 1 and end.hour == end.minute == end.second == end.microsecond == 0
                          and (end.year * 12 + end.month) - (start.year * 12 + start.month) == 1)
            add(resource, "route53:zone", Decimal(1), "full hosted-zone month charge; not hourly prorated",
                None if zones is not None and 1 <= zones <= 25 and full_month
                else "requires one whole UTC calendar month and confirmed account zone count 1..25")
        elif kind in ("aws_efs_file_system", "aws_s3_bucket"):
            key = "efs:standard" if kind == "aws_efs_file_system" else "s3:standard"
            gb = supplied(resource, "standard_gb")
            add(resource, key, gb * hours / monthly_hours if gb is not None else None,
                "explicit average Standard GB prorated using monthly_hours; other classes excluded",
                "EFS One Zone pricing unsupported" if kind == "aws_efs_file_system"
                and value.get("availability_zone_name") else None)
        else:
            resource["status"] = "unknown"
            add(resource, "unsupported", None, "not inferred from resource name",
                f"unsupported charge model for {kind}")
    require(consumed == {(address, key) for address, values in usage.items() for key in values},
            "unrecognized/unused usage key")
    priced = [r for r in rows if r["status"] == "priced"]
    # Sum displayed rounded rows so TXT/CSV/JSON reconcile exactly; retain exact Decimal values.
    subtotal = sum((Decimal(r["amount"]) for r in priced), Decimal(0))
    exact = sum((Decimal(r["amount_exact"]) for r in priced), Decimal(0))
    return {"period": config["period"], "hours": number(hours), "monthly_hours": number(monthly_hours),
            "currency": config["currency"], "resources": rows, "priced_subtotal": money(subtotal),
            "priced_subtotal_exact": number(exact), "complete_total": None,
            "rounding": "Decimal ROUND_HALF_UP per line to 0.01; subtotal sums rounded lines"}, {
                "priced": len(priced), "unknown": len(rows) - len(priced), "modeled_lines": len(rows),
                "complete": False, "exclusions": EXCLUSIONS,
            }


def actuals(document, now):
    if document is None:
        return {"status": "unavailable", "reason": "no recorded billing export supplied",
                "source": None, "resources": [], "billed_subtotal": None}
    require(type(document.get("schema_version")) is int and document["schema_version"] == 1,
            "unsupported billing export version")
    require(document.get("source") == "aws-ce:GetCostAndUsage", "unsupported billing source")
    require(document.get("status") in (None, "unavailable"), "unsupported billing status")
    collected = stamp(document["collected_at"])
    require(collected <= now, "billing collection timestamp is in the future")
    if document.get("status") == "unavailable":
        require(bool(document.get("reason")), "unavailable actuals require a reason")
        return {"status": "unavailable", "reason": document["reason"], "source": document["source"],
                "collected_at": document["collected_at"], "resources": [], "billed_subtotal": None}
    request, response = document["request"], document["response"]
    require(not response.get("NextPageToken"), "billing export has an unconsumed NextPageToken")
    require(not request.get("NextPageToken"), "billing export must start with first page")
    metrics = request["Metrics"]
    require(len(metrics) == 1 and metrics[0] in {
        "AmortizedCost", "UnblendedCost", "NetAmortizedCost", "NetUnblendedCost"
    }, "exactly one supported cost metric required")
    metric = metrics[0]
    require("Filter" in request, "record explicit account/tag Filter ({} means account-wide)")
    require(isinstance(request["Filter"], dict), "Filter must be an object")
    require(request["Granularity"] in ("DAILY", "MONTHLY"), "unsupported billing granularity")
    start, end = request["TimePeriod"]["Start"], request["TimePeriod"]["End"]
    # CE periods are exclusive UTC dates.
    def date(value):
        require(re.fullmatch(r"\d{4}-\d{2}-\d{2}", value) is not None, "billing dates must be YYYY-MM-DD")
        return stamp(value + "T00:00:00Z")
    require(date(start) < date(end), "invalid billing request period")
    rows, currencies, cursor, estimated, empty_interval = [], set(), start, False, False
    require(isinstance(response.get("ResultsByTime"), list), "ResultsByTime must be an array")
    for interval in response["ResultsByTime"]:
        times = interval["TimePeriod"]
        require(times["Start"] == cursor and date(cursor) < date(times["End"]) <= date(end),
                "billing periods must be ordered, contiguous, nonoverlapping and within request")
        cursor = times["End"]
        require(isinstance(interval["Estimated"], bool), "billing Estimated flag required")
        require(interval["Estimated"] or date(times["End"]) <= collected,
                "final billing interval ends after collection")
        estimated = estimated or interval["Estimated"]
        groups = interval.get("Groups", [])
        grouped = bool(request.get("GroupBy"))
        require(grouped or not groups, "unexpected billing groups")
        entries = [(group["Keys"], group["Metrics"]) for group in groups] if grouped else [([], interval["Total"])]
        empty_interval = empty_interval or not entries
        seen = set()
        for keys, amounts in entries:
            require(len(keys) == len(request.get("GroupBy", [])), "billing group key count mismatch")
            identity = tuple(keys)
            require(identity not in seen, "duplicate billing group")
            seen.add(identity)
            value = amounts[metric]
            currency = value["Unit"]
            require(re.fullmatch(r"[A-Z]{3}", currency) is not None, "invalid billing currency")
            currencies.add(currency)
            amount = decimal(value["Amount"], "billed amount", negative=True)
            rows.append({"id": f"{times['Start']}/{json.dumps(keys)}", "period": times, "keys": keys,
                         "amount_exact": number(amount), "amount": money(amount), "currency": currency})
    require(len(currencies) <= 1, "mixed billing currencies")
    available = bool(rows) and cursor == end and not empty_interval
    age = now - collected
    return {
        "status": "available" if available else "unavailable",
        "reason": None if available else "empty or incomplete billing data",
        "source": document["source"], "collected_at": document["collected_at"],
        "age_hours": number((Decimal(age.days * 86400 + age.seconds)
                             + Decimal(age.microseconds) / 1000000) / 3600),
        "period": request["TimePeriod"], "metric": metric,
        "scope": "provider-returned account/tag scope; not attributed to inventory",
        "filters": request["Filter"], "group_by": request.get("GroupBy", []),
        "granularity": request["Granularity"], "estimated": estimated,
        "currency": next(iter(currencies), None), "resources": rows if available else [],
        "observed_line_count": len(rows),
        "billed_subtotal": money(sum((Decimal(r["amount"]) for r in rows), Decimal(0))) if available else None,
        "billed_subtotal_exact": number(sum((Decimal(r["amount_exact"]) for r in rows), Decimal(0))) if available else None,
        "rounding": "Decimal ROUND_HALF_UP per line; credits/refunds retain sign",
    }


def build(config, inventory_doc, price_doc, billing_doc=None, now=None):
    with localcontext() as context:
        context.prec = 50
        return _build(config, inventory_doc, price_doc, billing_doc, now)


def _build(config, inventory_doc, price_doc, billing_doc=None, now=None):
    now = now or datetime.now(timezone.utc)
    require(type(config.get("schema_version")) is int and config["schema_version"] == 1,
            "unsupported configuration version")
    require(re.fullmatch(r"\d{12}", config["account_id"]) is not None, "account_id must be 12 digits")
    require(re.fullmatch(r"[a-z]{2}(?:-[a-z]+)+-\d", config["region"]) is not None, "invalid AWS region")
    require(re.fullmatch(r"[A-Z]{3}", config["currency"]) is not None, "invalid estimate currency")
    period(config["period"])
    require(set(config) <= {"schema_version", "account_id", "region", "currency", "period", "monthly_hours",
                            "usage", "price_bindings"}, "unknown configuration key")
    resources, state = inventory(inventory_doc)
    for resource in resources:
        resource["account_id"], resource["region"] = config["account_id"], config["region"]
        resource["resource_id"] = resource["id"]
        resource["identity"] = "/".join(("aws", config["account_id"], config["region"],
                                         resource["type"], resource["id"] or resource["address"]))
    catalog = prices(price_doc, config, now)
    for resource in resources:
        resource["currency"] = config["currency"]
        resource["details"] = resource_details(resource, catalog, config)
    estimates, coverage = estimate(resources, catalog, config)
    estimates["groups"] = estimate_groups(estimates["resources"], resources)
    billed = actuals(billing_doc, now)
    warnings = ["Estimates and actuals are independent; never sum them.",
                "Recorded export provenance is validated structurally, not authenticated by AWS.",
                "Inventory region/account is operator-declared; keep exports from one account and region.",
                "First-tier list prices are not negotiated rates or an invoice."]
    if billed["status"] == "unavailable":
        warnings.append("Actuals unavailable: " + billed["reason"])
    elif billed["estimated"]:
        warnings.append("AWS marks billing data estimated; not a finalized invoice.")
    if billed["status"] == "available":
        if billed["currency"] != config["currency"]:
            warnings.append("Actual and estimate currencies differ; no conversion or combined total.")
        estimate_start, estimate_end = period(config["period"])
        billed_start, billed_end = (stamp(billed["period"][key] + "T00:00:00Z")
                                   for key in ("Start", "End"))
        if (estimate_start, estimate_end) != (billed_start, billed_end):
            warnings.append("Actual and estimate periods differ; no extrapolation or combined total.")
    return {"schema_version": 1, "metadata": {
        "provider": "aws", "generated_at": now.isoformat(), "inventory_state": state,
        "region": config["region"], "account_id": config["account_id"],
        "estimate_currency": config["currency"],
    }, "resources": [{k: v for k, v in r.items() if k != "values"} for r in resources],
        "estimates": estimates, "actuals": billed, "coverage": coverage, "warnings": warnings}


CSV_FIELDS = ["section", "id", "status", "component", "quantity", "unit", "currency",
              "period_start", "period_end", "amount", "amount_exact", "source", "region",
              "sku", "rate_code", "rate", "as_of", "collected_at", "assumption", "reason",
              "resource_count", "per_resource_amount", "resource_details"]


def csv_text(report):
    stream = io.StringIO(newline="")
    writer = csv.DictWriter(stream, fieldnames=CSV_FIELDS)
    writer.writeheader()
    estimates = report["estimates"]
    for resource in report["resources"]:
        writer.writerow({"section": "inventory", "id": resource["identity"],
                         "status": resource["status"], "component": resource["type"],
                         "resource_count": 1, "region": resource["region"],
                         "resource_details": json.dumps(resource["details"], sort_keys=True)})
    for row in estimates["resources"]:
        price = row["price"] or {}
        writer.writerow({
            "section": "estimate", "id": row["id"], "status": row["status"],
            "component": row["component"], "quantity": row["quantity"], "unit": row["unit"],
            "currency": estimates["currency"], "period_start": estimates["period"]["start"],
            "period_end": estimates["period"]["end"], "amount": row["amount"],
            "amount_exact": row["amount_exact"], "source": price.get("source"),
            "region": price.get("region"), "sku": price.get("sku"), "rate_code": price.get("rate_code"),
            "rate": price.get("rate"), "as_of": price.get("as_of"),
            "collected_at": price.get("collected_at"), "assumption": row["assumption"], "reason": row["reason"],
        })
    for index, group in enumerate(estimates["groups"]):
        writer.writerow({"section": "estimate_group", "id": str(index), "component": group["component"],
                         "status": "priced" if group["complete"] else "incomplete",
                         "quantity": group["quantity"], "unit": group["unit"], "currency": group["currency"],
                         "amount": group["priced_subtotal"], "resource_count": group["resource_count"],
                         "per_resource_amount": group["per_resource_amount"],
                         "reason": None if group["complete"] else "priced subtotal only; unknown charges excluded",
                         "assumption": json.dumps({"role": group["role"], "instance_type": group["instance_type"],
                                                   "line_ids": group["line_ids"]})})
    billed = report["actuals"]
    for row in billed["resources"]:
        writer.writerow({
            "section": "actual", "id": row["id"], "status": billed["status"],
            "component": json.dumps(row["keys"]), "currency": row["currency"],
            "period_start": row["period"]["Start"], "period_end": row["period"]["End"],
            "amount": row["amount"], "amount_exact": row["amount_exact"], "source": billed["source"],
            "collected_at": billed["collected_at"],
            "assumption": json.dumps({"metric": billed["metric"], "filters": billed["filters"],
                                      "scope": billed["scope"], "estimated": billed["estimated"]}),
        })
    writer.writerow({"section": "estimate_subtotal", "status": "incomplete",
                     "currency": estimates["currency"], "amount": estimates["priced_subtotal"],
                     "amount_exact": estimates["priced_subtotal_exact"]})
    writer.writerow({"section": "actual_subtotal", "status": billed["status"],
                     "currency": billed.get("currency"), "amount": billed["billed_subtotal"],
                     "amount_exact": billed.get("billed_subtotal_exact"), "reason": billed.get("reason")})
    return stream.getvalue()


def txt_text(report):
    estimate_data, billed, coverage = report["estimates"], report["actuals"], report["coverage"]
    lines = ["AWS cost report v1 - incomplete provider-priced estimate", "",
             "Metadata: " + json.dumps(report["metadata"], sort_keys=True),
             "Estimate period: " + json.dumps(estimate_data["period"]),
             f"Hours: {estimate_data['hours']}; monthly_hours: {estimate_data['monthly_hours']}",
             estimate_data["rounding"], "", "INFRASTRUCTURE INVENTORY (counts are not usage units)",
             f"{'Resource':<50} {'Role':<12} {'Type':<16} {'Count':>6} {'vCPU':>6} {'RAM GiB':>8}"]
    for resource in report["resources"]:
        detail = resource["details"]
        lines.append(f"{resource['address']:<50} {detail['role'] or 'unknown':<12} "
                     f"{detail['instance_type'] or resource['type']:<16} "
                     f"{str(detail['instance_count']) if detail['instance_count'] is not None else '1':>6} "
                     f"{detail['vcpu'] or 'unknown':>6} {detail['memory_gib'] or 'unknown':>8}")
        lines.append("  " + json.dumps(detail, sort_keys=True))
    lines.extend(["", "ESTIMATE CHARGE LINES (usage displayed to 6 decimals; full precision in JSON/CSV)",
                  f"{'Component / resource':<70} {'Quantity':>16} {'Amount':>14} Status"])
    for row in estimate_data["resources"]:
        lines.append(f"{row['id']:<70} {display_quantity(row['quantity']):>16} "
                     f"{row['amount'] or 'unknown':>14} {row['status']}")
        lines.append("  " + json.dumps({k: row[k] for k in ("unit", "price", "assumption", "reason")}, sort_keys=True))
    lines.extend(["", "GROUP ROLLUPS (same ledger, not additional charges)",
                  f"{'Component / node role / instance type':<55} {'Count':>6} {'Usage':>18} {'Per resource':>14} {'Priced subtotal':>16}"])
    for group in estimate_data["groups"]:
        name = " / ".join(v for v in (group["component"], group["role"], group["instance_type"]) if v)
        usage = display_quantity(group["quantity"]) + " " + group["unit"]
        lines.append(f"{name:<55} {group['resource_count']:>6} {usage:>18} "
                     f"{group['per_resource_amount'] or 'unknown':>14} {group['priced_subtotal']:>16}"
                     + (" (incomplete)" if not group["complete"] else ""))
    lines.extend(["", f"PRICED SUBTOTAL ({estimate_data['currency']}): {estimate_data['priced_subtotal']}",
                  "COMPLETE TOTAL: unknown (exclusions remain)",
                  f"Coverage: {coverage['priced']}/{coverage['modeled_lines']} priced charge lines; "
                  f"{coverage['unknown']} unknown (not spend coverage).",
                  "", "ACTUAL BILLED COSTS (separate; never added to estimate)",
                  json.dumps({k: v for k, v in billed.items() if k != "resources"}, sort_keys=True),
                  f"{'Period / provider group':<70} {'Amount':>14} Currency"])
    for row in billed["resources"]:
        lines.append(f"{row['id']:<70} {row['amount']:>14} {row['currency']}")
    lines.extend(["", "Exclusions:"] + coverage["exclusions"] + ["", "Warnings:"] + report["warnings"])
    return "\n".join(lines) + "\n"


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--inventory", required=True, help="saved terraform show -json plan/state")
    parser.add_argument("--prices", required=True, help="recorded AWS GetProducts envelope")
    parser.add_argument("--config", required=True, help="version 1 scenario JSON")
    parser.add_argument("--billing", help="recorded Cost Explorer envelope")
    parser.add_argument("--output", required=True, help="artifact stem, without extension")
    args = parser.parse_args(argv)
    try:
        with localcontext() as context:
            context.prec = 50
            paths = {"inventory": args.inventory, "prices": args.prices, "config": args.config}
            if args.billing:
                paths["billing"] = args.billing
            documents = {key: load(path) for key, path in paths.items()}
            report = build(documents["config"], documents["inventory"], documents["prices"],
                           documents.get("billing"))
            report["metadata"]["inputs"] = {
                key: {"sha256": hashlib.sha256(Path(path).read_bytes()).hexdigest()}
                for key, path in paths.items()
            }
            contents = {"json": json.dumps(report, indent=2, sort_keys=True) + "\n",
                        "csv": csv_text(report), "txt": txt_text(report)}
        targets = [Path(args.output + "." + extension) for extension in contents]
        require(not ({p.resolve() for p in targets} & {Path(p).resolve() for p in paths.values()}),
                "output would overwrite input evidence")
        # Validate/render everything before publishing. Each file is replaced atomically, mode 0600.
        for target, content in zip(targets, contents.values()):
            temporary = None
            try:
                with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", newline="",
                                                 dir=target.parent, delete=False) as handle:
                    temporary = Path(handle.name)
                    handle.write(content)
                os.replace(temporary, target)
            finally:
                if temporary is not None and temporary.exists():
                    temporary.unlink()
    except (ReportError, OSError, ValueError, KeyError, TypeError, AttributeError, InvalidOperation) as exc:
        print(f"cost-report: {exc}; report not completed (existing files may be stale)", file=sys.stderr)
        return 2
    print("Wrote " + ", ".join(str(p) for p in targets))
    return 0


if __name__ == "__main__":
    sys.exit(main())

import copy
import csv
import importlib.util
import io
import json
import os
import shutil
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timezone
from decimal import Decimal


ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "tests" / "fixtures" / "cost"
SPEC = importlib.util.spec_from_file_location("cost_report", ROOT / "scripts" / "cost_report.py")
cost = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(cost)
NOW = datetime(2026, 2, 3, tzinfo=timezone.utc)


class CostReportTests(unittest.TestCase):
    def setUp(self):
        self.config, self.inventory, self.prices, self.billing = [
            cost.load(FIXTURES / (name + ".json"))
            for name in ("config", "inventory", "prices", "billing")
        ]

    def report(self, billing=True):
        return cost.build(self.config, self.inventory, self.prices,
                          self.billing if billing else None, now=NOW)

    def product(self, index=0):
        return self.prices["responses"][0]["PriceList"][index]

    def dimension(self, index=0):
        return self.product(index)["terms"]["OnDemand"]["test"]["priceDimensions"]["test"]

    def resources(self):
        return self.inventory["planned_values"]["root_module"]["resources"]

    def test_saved_plan_quantities_and_reconciliation(self):
        report = self.report()
        rows = report["estimates"]["resources"]
        self.assertEqual(report["schema_version"], 1)
        self.assertEqual(report["estimates"]["hours"], "744")
        self.assertEqual(next(r for r in rows if r["component"] == "ec2:t3.medium")["amount"], "30.95")
        self.assertEqual(next(r for r in rows if r["component"] == "ebs:gp3")["amount"], "1.63")
        self.assertEqual(sum(Decimal(r["quantity"]) for r in rows if r["component"] == "ipv4:hours"), 1488)
        self.assertEqual(report["estimates"]["priced_subtotal"], "78.50")
        self.assertEqual(report["actuals"]["billed_subtotal"], "80.00")
        self.assertEqual(report["actuals"]["metric"], "AmortizedCost")
        self.assertIsNone(report["estimates"]["complete_total"])
        self.assertFalse(report["coverage"]["complete"])
        csv_rows = list(csv.DictReader(io.StringIO(cost.csv_text(report))))
        for section, value in (("estimate", "78.50"), ("actual", "80.00")):
            total = sum((Decimal(r["amount"]) for r in csv_rows if r["section"] == section and r["amount"]), Decimal(0))
            self.assertEqual(total, Decimal(value))
            self.assertIn(value, cost.txt_text(report))
        self.assertIn("TEST-EC2", cost.txt_text(report))
        self.assertIn("no recorded", self.report(billing=False)["warnings"][-1])
        self.assertEqual(report["resources"][0]["identity"],
                         "aws/000000000000/us-east-1/aws_instance/aws_instance.bastion[0]")
        self.assertEqual(sum(Decimal(g["priced_subtotal"]) for g in report["estimates"]["groups"]), Decimal("78.50"))

    def test_infrastructure_specs_counts_and_rollups_in_every_format(self):
        report = self.report()
        detail = report["resources"][0]["details"]
        self.assertEqual(detail["role"], "bastion")
        self.assertEqual(detail["instance_count"], 1)
        self.assertEqual(detail["vcpu"], "2")
        self.assertEqual(detail["memory_gib"], "4")
        self.assertEqual(detail["disks"][0]["size_gb"], "20")
        self.assertEqual(detail["disks"][0]["iops"], "3000")
        self.assertEqual(detail["disks"][0]["throughput_mibps"], "125")
        self.assertIn("TEST-EC2", detail["hardware_source"])
        group = next(g for g in report["estimates"]["groups"] if g["component"] == "ec2:t3.medium")
        self.assertEqual(group["resource_count"], 1)
        self.assertEqual(group["quantity"], "744")
        self.assertEqual(group["per_resource_amount"], "30.95")
        self.assertEqual(group["priced_subtotal"], "30.95")
        csv_rows = list(csv.DictReader(io.StringIO(cost.csv_text(report))))
        inventory_row = next(r for r in csv_rows if r["section"] == "inventory")
        self.assertEqual(json.loads(inventory_row["resource_details"]), detail)
        groups = [r for r in csv_rows if r["section"] == "estimate_group"]
        self.assertEqual(sum(Decimal(r["amount"]) for r in groups), Decimal("78.50"))
        text = cost.txt_text(report)
        for label in ("INFRASTRUCTURE INVENTORY", "GROUP ROLLUPS", "vCPU", "RAM GiB", '"iops": "3000"'):
            self.assertIn(label, text)
        # Removing evidence must not infer a familiar instance's specifications/default disk settings.
        self.product()["product"]["attributes"].pop("vcpu")
        self.product()["product"]["attributes"].pop("memory")
        self.resources()[0]["values"]["root_block_device"][0].pop("iops")
        detail = self.report()["resources"][0]["details"]
        self.assertIsNone(detail["vcpu"])
        self.assertIsNone(detail["memory_gib"])
        self.assertIsNone(detail["disks"][0]["iops"])

    def test_deployed_and_child_module_resources(self):
        values = self.inventory.pop("planned_values")
        self.inventory["values"] = values
        child = self.resources_from(values).pop()
        values["root_module"]["child_modules"] = [{"resources": [child]}]
        self.assertEqual(self.report()["metadata"]["inventory_state"], "deployed")
        self.assertEqual(len(self.report()["resources"]), 6)

    def test_modular_bastion_address_retains_supported_pricing(self):
        self.resources()[0]["address"] = "module.bastion.aws_instance.bastion[0]"
        report = self.report()
        resource = next(r for r in report["resources"] if r["type"] == "aws_instance")
        row = next(r for r in report["estimates"]["resources"] if r["component"] == "ec2:t3.medium")
        self.assertEqual(resource["details"]["role"], "bastion")
        self.assertEqual(row["status"], "priced")
        self.assertEqual(row["amount"], "30.95")

    @staticmethod
    def resources_from(values):
        return values["root_module"]["resources"]

    def test_missing_price_and_usage_are_unknown_not_zero(self):
        self.config["price_bindings"].pop("ec2:t3.medium")
        self.config["usage"].pop('aws_nat_gateway.csk["0"]')
        report = self.report()
        rows = report["estimates"]["resources"]
        for key in ("ec2:t3.medium", "nat:gb", "s3:standard"):
            row = next(r for r in rows if r["component"] == key)
            self.assertEqual(row["status"], "unknown")
            self.assertIsNone(row["amount"])
        self.assertEqual(report["coverage"]["unknown"], 3)
        self.config["usage"]['aws_nat_gateway.csk["0"]'] = {"nat_gb": "0"}
        row = next(r for r in self.report()["estimates"]["resources"] if r["component"] == "nat:gb")
        self.assertEqual(row["amount"], "0.00")
        self.assertEqual(row["quantity"], "0")

    def test_no_nat_eip_double_count(self):
        report = self.report()
        eip = next(r for r in report["resources"] if r["type"] == "aws_eip")
        self.assertEqual(eip["status"], "included_at_owner")
        self.assertEqual(eip["owner"], 'aws_nat_gateway.csk["0"]')
        # A planned unknown EIP identity remains an exclusion, never adds a guessed address.
        self.resources()[2]["values"] = {}
        self.assertEqual(self.report()["estimates"]["priced_subtotal"], "78.50")
        self.assertGreater(self.report()["coverage"]["unknown"], report["coverage"]["unknown"])

    def test_ec2_eip_association_is_counted_once_when_proven(self):
        self.resources()[0]["values"]["id"] = "i-bastion"
        eip = {"address": "module.bastion.aws_eip.bastion[0]", "mode": "managed",
               "type": "aws_eip", "provider_name": "registry.terraform.io/hashicorp/aws",
               "values": {"id": "eipalloc-bastion", "public_ip": "192.0.2.10"}}
        association = {"address": "module.bastion.aws_eip_association.bastion[0]", "mode": "managed",
                       "type": "aws_eip_association", "provider_name": "registry.terraform.io/hashicorp/aws",
                       "values": {"allocation_id": "eipalloc-bastion", "instance_id": "i-bastion"}}
        self.resources().extend([eip, association])
        report = self.report()
        item = next(r for r in report["resources"] if r["address"] == eip["address"])
        self.assertEqual(item["status"], "included_at_owner")
        self.assertEqual(item["owner"], "aws_instance.bastion[0]")
        self.assertEqual(next(r for r in report["resources"] if r["address"] == association["address"])["status"],
                         "no_direct_charge")
        rows = report["estimates"]["resources"]
        self.assertEqual(sum(Decimal(r["quantity"]) for r in rows if r["component"] == "ipv4:hours"), 1488)

        association["values"]["instance_id"] = "i-unknown"
        report = self.report()
        self.assertTrue(any(r["status"] == "unknown" for r in report["estimates"]["resources"]
                            if r["id"].startswith(eip["address"])))

    def test_duplicates_and_inline_volume_overlap_rejected(self):
        duplicate = copy.deepcopy(self.resources()[0])
        self.resources().append(duplicate)
        with self.assertRaisesRegex(cost.ReportError, "duplicate resource address"):
            self.report()
        self.resources().pop()
        duplicate = copy.deepcopy(self.resources()[1])
        duplicate["address"] = "aws_nat_gateway.other"
        self.resources().append(duplicate)
        with self.assertRaisesRegex(cost.ReportError, "duplicate/shared"):
            self.report()
        self.resources().pop()
        self.resources()[0]["values"]["root_block_device"][0]["volume_id"] = "vol-test"
        self.resources().append({"address": "aws_ebs_volume.root", "mode": "managed",
                                 "type": "aws_ebs_volume", "provider_name": "registry.terraform.io/hashicorp/aws",
                                 "values": {"id": "vol-test", "type": "gp3", "size": 20}})
        with self.assertRaisesRegex(cost.ReportError, "inline and standalone"):
            self.report()

    def test_price_provenance_verification(self):
        mutations = [
            lambda: self.product()["product"]["attributes"].update(regionCode="eu-west-1"),
            lambda: self.product()["product"]["attributes"].update(operatingSystem="Windows"),
            lambda: self.product().update(serviceCode="AmazonS3"),
            lambda: self.dimension().update(unit="GB"),
            lambda: self.dimension().update(beginRange="1"),
            lambda: self.dimension().update(appliesTo=["conditional"]),
            lambda: self.dimension().update(pricePerUnit={"USD": "-0.1"}),
            lambda: self.dimension().update(pricePerUnit={"USD": "NaN"}),
            lambda: self.dimension().update(pricePerUnit={"EUR": "0.1"}),
            lambda: self.product()["terms"]["OnDemand"]["test"].update(effectiveDate="2027-01-01T00:00:00Z"),
        ]
        for mutate in mutations:
            original = copy.deepcopy(self.prices)
            with self.subTest(mutation=mutate):
                mutate()
                with self.assertRaises((cost.ReportError, KeyError)):
                    self.report()
            self.prices = original

    def test_raw_aws_price_strings_and_duplicate_skus(self):
        products = self.prices["responses"][0]["PriceList"]
        self.prices["responses"][0]["PriceList"] = [json.dumps(p) for p in products]
        self.assertEqual(self.report()["estimates"]["priced_subtotal"], "78.50")
        self.prices["responses"][0]["PriceList"].append(json.dumps(products[0]))
        with self.assertRaisesRegex(cost.ReportError, "duplicate pricing"):
            self.report()

    def test_bounded_tier_not_silently_extended(self):
        self.dimension()["endRange"] = "100"
        row = next(r for r in self.report()["estimates"]["resources"] if r["component"] == "ec2:t3.medium")
        self.assertIsNone(row["amount"])
        self.assertIn("tier", row["reason"])

    def test_unsupported_and_partial_unknown_inventory(self):
        self.resources().append({
            "address": "aws_lb.example", "type": "aws_lb", "mode": "managed",
            "provider_name": "registry.terraform.io/hashicorp/aws", "values": {}
        })
        report = self.report()
        self.assertIn("unsupported charge model", report["estimates"]["resources"][-1]["reason"])
        self.resources()[0]["values"].pop("root_block_device")
        self.assertIsNone(next(r for r in self.report()["estimates"]["resources"]
                               if r["component"] == "ebs:gp3")["amount"])

    def test_multiple_gateways_secondary_ips_and_actual_root_size(self):
        second = copy.deepcopy(self.resources()[1])
        second["address"] = 'aws_nat_gateway.csk["1"]'
        second["values"].update(id="nat-other", allocation_id="eip-other",
                                secondary_allocation_ids=["eip-secondary"])
        self.resources().append(second)
        self.resources()[0]["values"]["root_block_device"][0]["volume_size"] = 80
        rows = self.report()["estimates"]["resources"]
        self.assertEqual(sum(Decimal(r["quantity"]) for r in rows if r["component"] == "nat:hours"), 1488)
        self.assertEqual(sum(Decimal(r["quantity"]) for r in rows if r["component"] == "ipv4:hours"), 2976)
        self.assertEqual(next(r for r in rows if r["component"] == "ebs:gp3")["amount"], "6.52")
        second["values"]["allocation_id"] = "eipalloc-test"
        with self.assertRaisesRegex(cost.ReportError, "duplicated across NAT"):
            self.report()

    def test_monthly_and_partial_period_zone_assumptions(self):
        self.config["period"]["end"] = "2026-01-02T00:00:00Z"
        report = self.report()
        self.assertEqual(report["estimates"]["hours"], "24")
        zone = next(r for r in report["estimates"]["resources"] if r["component"] == "route53:zone")
        self.assertIsNone(zone["amount"])
        self.config["period"]["end"] = "2026-02-01T00:00:00Z"
        self.config["usage"]["aws_route53_zone.public[0]"]["account_zone_count"] = "26"
        zone = next(r for r in self.report()["estimates"]["resources"] if r["component"] == "route53:zone")
        self.assertIsNone(zone["amount"])

    def test_storage_exports_and_one_zone_exclusion(self):
        s3 = copy.deepcopy(self.product(1))
        s3.update(serviceCode="AmazonS3")
        s3["product"] = {"sku": "TEST-S3", "attributes": {"regionCode": "us-east-1",
                         "usagetype": "TimedStorage-ByteHrs", "volumeType": "Standard"}}
        s3["terms"]["OnDemand"]["test"]["sku"] = "TEST-S3"
        dim = s3["terms"]["OnDemand"]["test"]["priceDimensions"]["test"]
        dim.update(rateCode="TEST-S3.rate", pricePerUnit={"USD": "0.023"}, endRange="51200")
        self.prices["responses"][0]["PriceList"].append(s3)
        self.config["price_bindings"]["s3:standard"] = {"sku": "TEST-S3", "rate_code": "TEST-S3.rate"}
        self.config["usage"]["aws_s3_bucket.csk[0]"] = {"standard_gb": "100"}
        row = next(r for r in self.report()["estimates"]["resources"] if r["component"] == "s3:standard")
        self.assertIsNotNone(row["quantity"])
        self.assertIsNone(row["amount"])
        efs = copy.deepcopy(s3)
        efs["serviceCode"] = "AmazonEFS"
        efs["product"] = {"sku": "TEST-EFS", "attributes": {"regionCode": "us-east-1",
                          "usagetype": "TimedStorage-ByteHrs", "storageClass": "General Purpose"}}
        efs["terms"]["OnDemand"]["test"]["sku"] = "TEST-EFS"
        efs["terms"]["OnDemand"]["test"]["priceDimensions"]["test"].update(
            rateCode="TEST-EFS.rate", pricePerUnit={"USD": "0.30"}, endRange="Inf")
        self.prices["responses"][0]["PriceList"].append(efs)
        self.config["price_bindings"]["efs:standard"] = {"sku": "TEST-EFS", "rate_code": "TEST-EFS.rate"}
        self.resources().append({"address": "aws_efs_file_system.test", "mode": "managed",
                                 "type": "aws_efs_file_system", "provider_name": "registry.terraform.io/hashicorp/aws",
                                 "values": {}})
        self.config["usage"]["aws_efs_file_system.test"] = {"standard_gb": "50"}
        row = next(r for r in self.report()["estimates"]["resources"] if r["component"] == "efs:standard")
        self.assertEqual(row["amount"], "15.29")
        self.resources()[-1]["values"]["availability_zone_name"] = "us-east-1a"
        row = next(r for r in self.report()["estimates"]["resources"] if r["component"] == "efs:standard")
        self.assertIsNone(row["amount"])
        self.assertIn("One Zone", row["reason"])

    def test_malformed_inventory_and_deferred_plan(self):
        for mutation in ({"errored": True}, {"complete": False}, {"deferred_changes": [{}]}):
            original = copy.deepcopy(self.inventory)
            self.inventory.update(mutation)
            with self.assertRaises(cost.ReportError):
                self.report()
            self.inventory = original
        self.resources()[0]["provider_name"] = "example.org/fake/aws"
        with self.assertRaisesRegex(cost.ReportError, "provider"):
            self.report()

    def test_pagination_tokens_rejected_without_any_live_collector(self):
        self.prices["responses"][0]["NextToken"] = "unread"
        with self.assertRaisesRegex(cost.ReportError, "NextToken"):
            self.report()
        del self.prices["responses"][0]["NextToken"]
        self.billing["response"]["NextPageToken"] = "unread"
        with self.assertRaisesRegex(cost.ReportError, "NextPageToken"):
            self.report()

    def test_actual_negative_credits_scope_and_rounding(self):
        billed = self.report()["actuals"]
        self.assertEqual([r["amount"] for r in billed["resources"]], ["82.01", "-2.01"])
        self.assertEqual(billed["billed_subtotal_exact"], "80.000")
        self.assertEqual(billed["filters"], self.billing["request"]["Filter"])
        self.assertEqual(billed["age_hours"], "24")
        self.assertIn("not attributed", billed["scope"])
        # No estimate/actual combined total field.
        self.assertNotIn("total", self.report())

    def test_actual_currency_metric_and_group_validation(self):
        interval = self.billing["response"]["ResultsByTime"][0]
        interval["Groups"][1]["Metrics"]["AmortizedCost"]["Unit"] = "EUR"
        with self.assertRaisesRegex(cost.ReportError, "mixed billing currencies"):
            self.report()
        interval["Groups"][1]["Metrics"]["AmortizedCost"]["Unit"] = "USD"
        interval["Groups"].append(copy.deepcopy(interval["Groups"][0]))
        with self.assertRaisesRegex(cost.ReportError, "duplicate billing group"):
            self.report()
        interval["Groups"].pop()
        self.billing["request"]["Metrics"].append("UnblendedCost")
        with self.assertRaisesRegex(cost.ReportError, "metric"):
            self.report()

    def test_actuals_ungrouped_dont_sum_total_and_groups(self):
        interval = self.billing["response"]["ResultsByTime"][0]
        interval["Total"] = {"AmortizedCost": {"Amount": "999", "Unit": "USD"}}
        self.assertEqual(self.report()["actuals"]["billed_subtotal"], "80.00")
        del self.billing["request"]["GroupBy"]
        with self.assertRaisesRegex(cost.ReportError, "unexpected billing groups"):
            self.report()
        interval["Groups"] = []
        self.assertEqual(self.report()["actuals"]["billed_subtotal"], "999.00")

    def test_actual_periods_empty_unavailable_and_estimated(self):
        interval = self.billing["response"]["ResultsByTime"][0]
        self.billing["response"]["ResultsByTime"].append(copy.deepcopy(interval))
        with self.assertRaisesRegex(cost.ReportError, "periods"):
            self.report()
        self.billing["response"]["ResultsByTime"].pop()
        interval["Estimated"] = True
        self.assertIn("not a finalized invoice", self.report()["warnings"][-1])
        interval["TimePeriod"]["End"] = "2026-01-31"
        self.assertEqual(self.report()["actuals"]["status"], "unavailable")
        self.assertIsNone(self.report()["actuals"]["billed_subtotal"])
        self.assertEqual(self.report()["actuals"]["resources"], [])
        self.billing["response"]["ResultsByTime"] = []
        self.assertEqual(self.report()["actuals"]["status"], "unavailable")
        self.billing = {"schema_version": 1, "source": "aws-ce:GetCostAndUsage",
                        "collected_at": "2026-02-02T00:00:00Z",
                        "status": "unavailable", "reason": "AccessDenied in separately recorded export"}
        self.assertIn("AccessDenied", self.report()["actuals"]["reason"])

    def test_period_currency_config_and_stale_usage_rejected(self):
        self.config["period"]["end"] = self.config["period"]["start"]
        with self.assertRaisesRegex(cost.ReportError, "period"):
            self.report()
        self.config["period"]["end"] = "2026-02-01T00:00:00Z"
        self.config["usage"]["aws_vpc.csk[0]"] = {"standard_gb": "100"}
        with self.assertRaisesRegex(cost.ReportError, "usage key"):
            self.report()
        del self.config["usage"]["aws_vpc.csk[0]"]
        self.config["currency"] = "usd"
        with self.assertRaisesRegex(cost.ReportError, "currency"):
            self.report()

    def test_cli_make_artifacts_permissions_and_failures(self):
        with tempfile.TemporaryDirectory() as directory:
            stem = str(Path(directory) / "report")
            command = [sys.executable, str(ROOT / "scripts" / "cost_report.py"),
                       "--config", str(FIXTURES / "config.json"), "--inventory", str(FIXTURES / "inventory.json"),
                       "--prices", str(FIXTURES / "prices.json"), "--billing", str(FIXTURES / "billing.json"),
                       "--output", stem]
            result = subprocess.run(command, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            for extension in ("json", "txt", "csv"):
                self.assertEqual(os.stat(stem + "." + extension).st_mode & 0o777, 0o600)
            report = cost.load(stem + ".json")
            self.assertEqual(report["estimates"]["priced_subtotal"], "78.50")
            self.assertEqual(len(report["metadata"]["inputs"]["inventory"]["sha256"]), 64)
            broken = Path(directory) / "broken.json"
            for content in ("{", '{"schema_version":"1","schema_version":"2"}', '{}'):
                broken.write_text(content)
                failed = subprocess.run(command[:command.index("--prices") + 1] + [str(broken)] +
                                        command[command.index("--billing"):],
                                        capture_output=True, text=True)
                self.assertEqual(failed.returncode, 2)
                self.assertIn("not completed", failed.stderr)
                self.assertEqual(cost.load(stem + ".json")["estimates"]["priced_subtotal"], "78.50")
            dry_run = subprocess.run(["make", "-n", "cost-report", "PREFIX=fixture",
                                      "INVENTORY=plan.json", "PRICES=prices.json", "COST_CONFIG=scenario.json"],
                                     cwd=ROOT, capture_output=True, text=True)
            self.assertEqual(dry_run.returncode, 0)
            self.assertIn("cost_report.py", dry_run.stdout)
            self.assertNotIn("tf-wrap", dry_run.stdout)
            self.assertNotIn("aws ", dry_run.stdout)
            make_run = subprocess.run(
                ["make", "cost-report", "PREFIX=fixture", f"TF_ROOT={directory}",
                 f"SCRIPTS={ROOT / 'scripts'}", f"PYTHON={sys.executable}",
                 f"INVENTORY={FIXTURES / 'inventory.json'}", f"PRICES={FIXTURES / 'prices.json'}",
                 f"COST_CONFIG={FIXTURES / 'config.json'}", f"BILLING={FIXTURES / 'billing.json'}"],
                cwd=ROOT, capture_output=True, text=True)
            self.assertEqual(make_run.returncode, 0, make_run.stderr)
            make_report = cost.load(Path(directory) / "fixture-cost-report-v1.json")
            self.assertEqual(make_report["estimates"], report["estimates"])
            self.assertEqual(make_report["actuals"]["billed_subtotal"], "80.00")

    def test_legacy_output_and_lifecycle_contracts(self):
        variables = (ROOT / "variables.tf").read_text()
        for name in ("write_cost_report", "cost_use_dynamic_pricing", "write_csk_prereqs_json"):
            self.assertRegex(variables, rf'variable "{name}" \{{[^}}]*default\s*=\s*true')
        outputs = (ROOT / "outputs.tf").read_text()
        self.assertIn('value       = var.write_cost_report ? local_file.cost_report[0].filename : ""', outputs)
        legacy = (ROOT / "cost_report.tf").read_text()
        self.assertIn('filename        = "${path.module}/${var.prefix}-cost-report.txt"', legacy)
        self.assertIn('file_permission = "0600"', legacy)
        self.assertIn("LEGACY INCOMPLETE", legacy)
        self.assertIn("DEPRECATED: incomplete assumed subtotal", legacy)
        self.assertIn('filename        = "${path.module}/${var.prefix}-csk-prereqs.json"',
                      (ROOT / "prereqs_json.tf").read_text())
        makefile = (ROOT / "Makefile").read_text()
        for action in ("plan", "apply", "destroy"):
            self.assertIn(f'{action}:\n\t@bash "$(SCRIPTS)/tf-wrap.sh" {action}', makefile)
        self.assertNotIn("cost_report.py", (ROOT / "scripts" / "tf-wrap.sh").read_text())

    @unittest.skipUnless(shutil.which("jq"), "legacy pricing lookup requires jq")
    def test_legacy_pricing_fallback_is_warned_without_cloud_access(self):
        with tempfile.TemporaryDirectory() as directory:
            stub = Path(directory) / "aws"
            stub.write_text("#!/bin/sh\nprintf '{\"PriceList\":[]}'\n")
            stub.chmod(0o700)
            environment = dict(os.environ, PATH=directory + os.pathsep + os.environ["PATH"])
            script = str(ROOT / "files" / "lookup-region-pricing.sh")
            for region in ("us-east-1", ""):
                result = subprocess.run(["bash", script], input=json.dumps({"region": region}),
                                        capture_output=True, text=True, env=environment)
                self.assertEqual(result.returncode, 0, result.stderr)
                output = json.loads(result.stdout)
                self.assertEqual(output["dynamic"], "false")
                self.assertEqual(output["ec2_hourly_usd"], "0.0416")
                self.assertEqual(output["gp3_per_gb_month_usd"], "0.08")
                self.assertEqual(output["region"], region)
                self.assertIn("WARNING", result.stderr)
                self.assertEqual(set(output), {
                    "ec2_hourly_usd", "nat_hourly_usd", "nat_data_per_gb_usd",
                    "public_ipv4_hourly_usd", "gp3_per_gb_month_usd", "efs_per_gb_month_usd",
                    "s3_per_gb_month_usd", "route53_zone_month_usd", "pricing_source",
                    "dynamic", "pricing_location", "region",
                })

    @unittest.skipUnless(shutil.which("jq"), "legacy pricing lookup requires jq")
    def test_legacy_full_price_success_and_denied_access_with_stub_only(self):
        with tempfile.TemporaryDirectory() as directory:
            export = copy.deepcopy(self.prices["responses"][0]["PriceList"])
            for service, rate in (("AmazonEFS", "0.30"), ("AmazonS3", "0.023")):
                extra = copy.deepcopy(export[1])
                extra["serviceCode"] = service
                extra["product"]["attributes"] = {"usagetype": "TimedStorage-ByteHrs", "location": "test-location"}
                extra["terms"]["OnDemand"]["test"]["priceDimensions"]["test"]["pricePerUnit"]["USD"] = rate
                export.append(extra)
            products = Path(directory) / "products.json"
            products.write_text(json.dumps({"PriceList": [json.dumps(p) for p in export]}))
            stub = Path(directory) / "aws"
            stub.write_text(
                f"#!{sys.executable}\n"
                "import json, os, sys\n"
                "service = sys.argv[sys.argv.index('--service-code') + 1]\n"
                "with open(os.environ['STUB_PRODUCTS']) as handle:\n"
                "    products = json.load(handle)['PriceList']\n"
                "print(json.dumps({'PriceList': [p for p in products "
                "if json.loads(p)['serviceCode'] == service]}))\n")
            stub.chmod(0o700)
            environment = dict(os.environ, PATH=directory + os.pathsep + os.environ["PATH"],
                               STUB_PRODUCTS=str(products))
            command = ["bash", str(ROOT / "files" / "lookup-region-pricing.sh")]
            result = subprocess.run(command, input='{"region":"us-east-1","instance_type":"t3.medium"}',
                                    capture_output=True, text=True, env=environment)
            self.assertEqual(result.returncode, 0, result.stderr)
            output = json.loads(result.stdout)
            self.assertEqual(output["dynamic"], "true")
            self.assertEqual(output["pricing_source"], "aws-pricing-api")
            self.assertEqual(output["s3_per_gb_month_usd"], "0.023")
            self.assertNotIn("WARNING", result.stderr)
            stub.write_text("#!/bin/sh\necho 'simulated AccessDenied' >&2\nexit 1\n")
            result = subprocess.run(command, input='{"region":"us-east-1"}',
                                    capture_output=True, text=True, env=environment)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(result.stdout)["dynamic"], "false")
            self.assertIn("WARNING", result.stderr)
            self.assertIn("AccessDenied", result.stderr)

    def test_new_version_is_integer_and_scope_periods_stay_separate(self):
        self.config["schema_version"] = "1"
        with self.assertRaisesRegex(cost.ReportError, "configuration version"):
            self.report()
        self.config["schema_version"] = 1
        # Actuals may have a different scope; they must never contaminate the estimate.
        for group in self.billing["response"]["ResultsByTime"][0]["Groups"]:
            group["Metrics"]["AmortizedCost"]["Unit"] = "EUR"
        self.config["period"]["end"] = "2026-01-02T00:00:00Z"
        report = self.report()
        self.assertEqual(report["actuals"]["currency"], "EUR")
        self.assertEqual(report["estimates"]["currency"], "USD")
        self.assertNotEqual(report["estimates"]["period"]["end"], report["actuals"]["period"]["End"])
        self.assertTrue(any("currencies differ" in warning for warning in report["warnings"]))
        self.assertTrue(any("periods differ" in warning for warning in report["warnings"]))


if __name__ == "__main__":
    unittest.main()

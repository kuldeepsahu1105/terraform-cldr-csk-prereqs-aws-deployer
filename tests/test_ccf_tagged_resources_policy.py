"""Verify discovery read grants and their scope without AWS."""
import json
import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def block(source, header):
    start = source.index(header)
    opening = source.index("{", start + len(header))
    depth = 1
    for index in range(opening + 1, len(source)):
        if source[index] == "{":
            depth += 1
        elif source[index] == "}":
            depth -= 1
            if depth == 0:
                return source[opening + 1:index]
    raise ValueError(f"Unclosed block: {header}")


class CcfTaggedResourcesPolicyTests(unittest.TestCase):
    def test_exact_unconditional_read_statement(self):
        source = (ROOT / "modules/identity/main.tf").read_text()
        policy = block(source, 'data "aws_iam_policy_document" "ccf_restricted_ec2"')
        self.assertRegex(policy, r"count\s*=\s*var\.create_iam_policies\s*\?\s*1\s*:\s*0")
        statements = re.findall(r"statement\s*\{([^{}]*)\}", policy)
        matches = [item for item in statements if 'sid       = "GetCcfTaggedResources"' in item]
        self.assertEqual(len(matches), 1)
        attributes = dict(re.findall(r"^\s*(\w+)\s*=\s*(.+?)\s*$", matches[0], re.M))
        self.assertEqual(attributes, {
            "sid": '"GetCcfTaggedResources"',
            "effect": '"Allow"',
            "actions": '["tag:GetResources"]',
            "resources": '["*"]',
        })
        self.assertEqual(re.findall(r'"tag:[^"]+"', source, re.I), ['"tag:GetResources"'])

    def test_policy_is_attached_to_the_restricted_user(self):
        source = (ROOT / "modules/identity/main.tf").read_text()
        policy = block(source, 'resource "aws_iam_policy" "ccf_restricted_ec2"')
        self.assertRegex(policy, r"count\s*=\s*var\.create_iam_policies\s*\?\s*1\s*:\s*0")
        self.assertRegex(policy, r"policy\s*=\s*data\.aws_iam_policy_document\.ccf_restricted_ec2\[0\]\.json")
        attachment = block(source, 'resource "aws_iam_user_policy_attachment" "ccf_restricted_ec2"')
        self.assertRegex(attachment, r"count\s*=\s*var\.create_iam_user\s*&&\s*var\.create_iam_policies\s*\?\s*1\s*:\s*0")
        self.assertRegex(attachment, r"user\s*=\s*aws_iam_user\.restricted\[0\]\.name")
        self.assertRegex(attachment, r"policy_arn\s*=\s*aws_iam_policy\.ccf_restricted_ec2\[0\]\.arn")
        root = (ROOT / "main.tf").read_text()
        identity = block(root, 'module "identity"')
        self.assertRegex(identity, r'(?m)^\s*source\s*=\s*"\./modules/identity"')
        for variable in ("create_iam_user", "create_iam_policies"):
            self.assertRegex(identity, rf"(?m)^\s*{variable}\s*=\s*var\.{variable}")


class Route53DiscoveryPolicyTests(unittest.TestCase):
    discovery_actions = {
        "route53:ListHostedZones",
        "route53:ListHostedZonesByName",
        "route53:ListHostedZonesByVPC",
    }

    def test_restricted_user_discovery_is_read_only_and_writes_stay_scoped(self):
        source = (ROOT / "modules/identity/main.tf").read_text()
        policy = block(source, 'data "aws_iam_policy_document" "ccf_restricted_route53"')
        statements = re.findall(r"statement\s*\{([^{}]*)\}", policy)
        discovery = [item for item in statements if "route53:ListHostedZonesByVPC" in item]
        self.assertEqual(len(discovery), 1)
        self.assertEqual(set(re.findall(r'"(route53:[^"]+)"', discovery[0])), self.discovery_actions)
        self.assertRegex(discovery[0], r'effect\s*=\s*"Allow"')
        self.assertRegex(discovery[0], r'resources\s*=\s*\["\*"\]')
        writes = [item for item in statements if "route53:ChangeResourceRecordSets" in item]
        self.assertEqual(len(writes), 1)
        self.assertRegex(writes[0], r"resources\s*=\s*local\.route53_zone_arns")
        self.assertNotIn("route53:GetChange", writes[0])
        attachment = block(source, 'resource "aws_iam_user_policy_attachment" "ccf_restricted_route53"')
        self.assertRegex(attachment, r"policy_arn\s*=\s*aws_iam_policy\.ccf_restricted_route53\[0\]\.arn")

    def test_evaluated_iam_model_completion_read_uses_change_not_zone_arns(self):
        source = (ROOT / "modules/identity/main.tf").read_text()
        policy = block(source, 'data "aws_iam_policy_document" "ccf_restricted_route53"')
        statements = re.findall(r"statement\s*\{([^{}]*)\}", policy)
        with tempfile.TemporaryDirectory(prefix="identity-route53-policy-") as directory:
            Path(directory, "main.tf").write_text(
                'locals {\nroute53_zone_arns = ["arn:aws:route53:::hostedzone/ZPRIVATE"]\n'
                'policy = jsonencode({Statement = [' +
                ",".join("{" + statement + "}" for statement in statements) + ']})\n}\n')
            result = subprocess.run(
                [os.environ.get("TF", "terraform"), "console", "-no-color"],
                input="local.policy\n", text=True, capture_output=True, cwd=directory,
                env={**os.environ, "CHECKPOINT_DISABLE": "1", "TF_IN_AUTOMATION": "1"},
                timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            evaluated = json.loads(json.loads(result.stdout))["Statement"]
            reads = [item for item in evaluated if "route53:GetChange" in item["actions"]]
            self.assertEqual(len(reads), 1)
            self.assertEqual(reads[0]["actions"], ["route53:GetChange"])
            self.assertEqual(reads[0]["resources"], ["arn:aws:route53:::change/*"])
            writes = [item for item in evaluated if "route53:ChangeResourceRecordSets" in item["actions"]]
            self.assertEqual(writes[0]["resources"], ["arn:aws:route53:::hostedzone/ZPRIVATE"])
            tag_reads = [item for item in evaluated if "route53:ListTagsForResource" in item["actions"]]
            self.assertEqual(len(tag_reads), 1)
            self.assertEqual(tag_reads[0]["resources"], ["arn:aws:route53:::hostedzone/ZPRIVATE"])

    def test_evaluated_bastion_policy_keeps_writes_scoped(self):
        source = (ROOT / "modules/bastion/main.tf").read_text()
        policy = block(source, 'resource "aws_iam_role_policy" "bastion_route53_read"')
        expression = "jsonencode({" + block(policy, "policy = jsonencode(") + "})"
        terraform = os.environ.get("TF", "terraform")
        env = {**os.environ, "CHECKPOINT_DISABLE": "1", "TF_IN_AUTOMATION": "1"}
        for zones in ([], ["arn:aws:route53:::hostedzone/ZPRIVATE"]):
            with self.subTest(zones=zones), tempfile.TemporaryDirectory(prefix="route53-policy-") as directory:
                Path(directory, "main.tf").write_text(
                    'variable "route53_hosted_zone_arns" { type = list(string) }\n'
                    'locals {\n  policy = ' + expression + '\n}\n'
                )
                result = subprocess.run(
                    [terraform, "console", "-no-color",
                     "-var=route53_hosted_zone_arns=" + json.dumps(zones)],
                    input="local.policy\n", text=True, capture_output=True,
                    cwd=directory, env=env, timeout=30,
                )
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                evaluated = json.loads(json.loads(result.stdout))
                discovery = [item for item in evaluated["Statement"] if item["Resource"] == "*"]
                self.assertEqual(len(discovery), 1)
                self.assertEqual(set(discovery[0]["Action"]), self.discovery_actions)
                self.assertEqual(discovery[0]["Effect"], "Allow")
                scoped = [item for item in evaluated["Statement"] if item["Resource"] != "*"]
                self.assertEqual(len(scoped), 4 if zones else 0)
                for statement in scoped:
                    if statement["Action"] == ["route53:GetChange"]:
                        self.assertEqual(statement["Resource"], "arn:aws:route53:::change/*")
                        self.assertEqual(statement["Effect"], "Allow")
                    else:
                        self.assertEqual(statement["Resource"], zones)
                tag_reads = [item for item in scoped if "route53:ListTagsForResource" in item["Action"]]
                self.assertEqual(len(tag_reads), 1 if zones else 0)
                if zones:
                    self.assertEqual(tag_reads[0]["Resource"], zones)
                writes = [item for item in scoped if "route53:ChangeResourceRecordSets" in item["Action"]]
                if zones:
                    self.assertEqual(len(writes), 2)
                    self.assertEqual(
                        writes[0]["Condition"]["ForAllValues:StringEquals"]["route53:ChangeResourceRecordSetsActions"],
                        ["CREATE", "UPSERT"],
                    )
                    self.assertEqual(
                        writes[0]["Condition"]["Null"]["route53:ChangeResourceRecordSetsActions"], "false",
                    )
                    self.assertEqual(writes[1]["Condition"], {
                        "ForAllValues:StringEquals": {
                            "route53:ChangeResourceRecordSetsActions": ["DELETE"],
                            "route53:ChangeResourceRecordSetsRecordTypes": ["AAAA"],
                        },
                        "Null": {
                            "route53:ChangeResourceRecordSetsActions": "false",
                            "route53:ChangeResourceRecordSetsRecordTypes": "false",
                        },
                    })


if __name__ == "__main__":
    unittest.main()

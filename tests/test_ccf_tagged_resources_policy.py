"""Verify the tagged-resource read grant and its attachment without AWS."""
import re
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


if __name__ == "__main__":
    unittest.main()

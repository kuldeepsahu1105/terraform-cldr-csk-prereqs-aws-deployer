"""Evaluate the EFS grant from the real IAM source without AWS providers or calls."""
import json
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


@unittest.skipUnless(shutil.which("terraform"), "terraform is required")
class EfsTagPolicyTests(unittest.TestCase):
    def test_exact_filesystem_grant_and_disabled_case(self):
        source = (ROOT / "modules/identity/main.tf").read_text()
        block = re.search(
            r'dynamic "statement" \{\s*for_each = ([^\n]+)\s*content \{([^}]+)\}\s*\}',
            source,
        )
        self.assertIsNotNone(block)
        collection, content = block.groups()
        for arn in ("", "arn:aws:elasticfilesystem:us-west-1:123456789012:file-system/fs-fixture"):
            with self.subTest(arn=arn), tempfile.TemporaryDirectory() as tmp:
                # Only replace the dynamic iterator; attributes/condition remain the source expressions.
                content = content.replace("statement.value", "resource")
                config = (
                    f'variable "efs_file_system_arn" {{ default = {json.dumps(arn)} }}\n'
                    f"locals {{ statements = [for resource in ({collection}) : {{{content}}}] }}\n"
                )
                Path(tmp, "main.tf").write_text(config)
                result = subprocess.run(
                    ["terraform", "console", "-no-color"],
                    input="jsonencode(local.statements)\n",
                    text=True, capture_output=True, cwd=tmp, check=True,
                )
                statements = json.loads(json.loads(result.stdout.strip()))
                self.assertEqual(
                    statements,
                    [{"sid": "TagStackEfs", "effect": "Allow",
                      "actions": ["elasticfilesystem:TagResource"], "resources": [arn]}] if arn else [],
                )

    def test_root_wires_managed_filesystem_arn_to_attached_policy(self):
        self.assertRegex((ROOT / "main.tf").read_text(),
                         r"efs_file_system_arn\s*=\s*module\.efs\.arn")
        self.assertRegex((ROOT / "modules/efs/outputs.tf").read_text(),
                         r'output "arn" \{\s*value = var.create_efs \? aws_efs_file_system.ccf_awc\[0\].arn : ""')
        source = (ROOT / "modules/identity/main.tf").read_text()
        self.assertRegex(source, r'policy\s*=\s*data\.aws_iam_policy_document\.ccf_restricted_ec2\[0\].json')
        attachment = source.split('resource "aws_iam_user_policy_attachment" "ccf_restricted_ec2"', 1)[1]
        self.assertIn("policy_arn = aws_iam_policy.ccf_restricted_ec2[0].arn", attachment)


if __name__ == "__main__":
    unittest.main()

"""Evaluate the actual public subnet tag expression offline, without providers."""
import json
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


@unittest.skipUnless(shutil.which("terraform"), "terraform is required")
class PublicSubnetTagsTests(unittest.TestCase):
    def test_public_tag_expression_excludes_internal_elb(self):
        source = (ROOT / "modules/network/main.tf").read_text()
        public = source.split('resource "aws_subnet" "csk_public" {', 1)[1]
        expression = re.search(r"\n  tags = (.*?)\n\n  lifecycle", public, re.S).group(1)
        for enabled in (False, True):
            for inherited in ("common", "subnet", "both", "none"):
                with self.subTest(enabled=enabled, inherited=inherited), tempfile.TemporaryDirectory() as tmp:
                    key = "kubernetes.io/role/internal-elb"
                    common = {"Owner": "test"}
                    subnet = {"Custom": "retained"}
                    if inherited in ("common", "both"):
                        common[key] = "1"
                    if inherited in ("subnet", "both"):
                        subnet[key] = "1"
                    config = (
                        f"locals {{ common_tags = {json.dumps(common)} }}\n"
                        f"variable \"enable_public_subnet_elb_tag\" {{ default = {str(enabled).lower()} }}\n"
                        f"locals {{ evaluated = {expression} }}\n"
                    )
                    config = config.replace("each.value.tags", json.dumps(subnet))
                    config = config.replace("each.value.name", '"public-test"')
                    Path(tmp, "main.tf").write_text(config)
                    result = subprocess.run(
                        ["terraform", "console", "-no-color"],
                        input="jsonencode(local.evaluated)\n", text=True,
                        capture_output=True, cwd=tmp, check=True,
                    )
                    tags = json.loads(json.loads(result.stdout.strip()))
                    self.assertNotIn(key, tags)
                    self.assertEqual(tags["Owner"], "test")
                    self.assertEqual(tags["Custom"], "retained")
                    self.assertEqual(tags["Name"], "public-test")
                    self.assertEqual(tags.get("kubernetes.io/role/elb"), "1" if enabled else None)


if __name__ == "__main__":
    unittest.main()

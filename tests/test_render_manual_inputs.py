import base64
import copy
import gzip
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("render_manual", ROOT / "scripts/render-manual-inputs.py")
render = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(render)


def plan():
    def resource(kind, **values):
        return {"type": kind, "values": values}

    return {"planned_values": {"root_module": {"child_modules": [{"resources": [
        *[resource("aws_iam_policy", name="test-" + name,
                   policy=json.dumps({"Statement": [{"Action": "s3:ListBucket"}]}))
          for name in ("ec2", "glue", "iam", "route53", "s3")],
        resource("aws_iam_role_policy", name="test-elb",
                 policy=json.dumps({"Statement": [{"Action": "elasticloadbalancing:DescribeLoadBalancers"}]})),
        resource("aws_iam_role_policy", name="test-ec2",
                 policy=json.dumps({"Statement": [{"Action": "ec2:DescribeInstances"}]})),
        resource("aws_iam_role", assume_role_policy='{"Statement":[]}'),
        resource("aws_iam_policy", name="ccf-restricted-test-workload-boundary", policy='{"Statement":[]}'),
        resource("aws_instance", ami="ami-test", instance_type="t3.medium",
                 root_block_device=[{"volume_size": 20}],
                 user_data_base64=base64.b64encode(gzip.compress(b"#!/bin/bash\necho test\n")).decode()),
    ]}]}}}


class RenderTests(unittest.TestCase):
    def test_policies_and_compressed_bootstrap_are_exported_without_secrets(self):
        with tempfile.TemporaryDirectory() as work:
            directory = Path(work)
            render.export(plan(), directory)
            manifest = json.loads((directory / "manifest.json").read_text())
            self.assertEqual(len(manifest["workload_policies"]), 5)
            self.assertEqual(manifest["bastion_inline_policies"], ["test-ec2", "test-elb"])
            self.assertEqual(gzip.decompress((directory / "bastion-user-data.gz").read_bytes()),
                             (directory / "bastion-user-data.sh").read_bytes())
            self.assertEqual(base64.b64decode((directory / "bastion-user-data.base64.txt").read_text()),
                             (directory / "bastion-user-data.gz").read_bytes())
            self.assertFalse(any("key" in path.name for path in directory.iterdir()))
            self.assertEqual((directory / "manifest.json").stat().st_mode & 0o777, 0o600)

    def test_unknown_policy_does_not_leave_partial_artifacts(self):
        data = plan()
        data["planned_values"]["root_module"]["child_modules"][0]["resources"][0]["values"]["policy"] = None
        with tempfile.TemporaryDirectory() as work:
            with self.assertRaisesRegex(ValueError, "unknown"):
                render.export(data, Path(work))
            self.assertEqual(list(Path(work).iterdir()), [])

    def test_will_not_overwrite_existing_artifacts(self):
        with tempfile.TemporaryDirectory() as work:
            directory = Path(work)
            (directory / "test-s3.json").write_text("original")
            with self.assertRaisesRegex(ValueError, "overwrite"):
                render.export(plan(), directory)
            self.assertEqual((directory / "test-s3.json").read_text(), "original")

    def test_stale_checkout_and_oversize_userdata_fail_closed(self):
        for missing_grant in (True, False):
            data = copy.deepcopy(plan())
            items = data["planned_values"]["root_module"]["child_modules"][0]["resources"]
            if missing_grant:
                items[:] = [item for item in items if item["values"].get("name") != "test-elb"]
            else:
                items[-1]["values"]["user_data_base64"] = base64.b64encode(b"x" * 16385).decode()
            with tempfile.TemporaryDirectory() as work:
                with self.assertRaises(ValueError):
                    render.export(data, Path(work))
                self.assertEqual(list(Path(work).iterdir()), [])

    def test_runbook_shell_blocks_parse(self):
        for document in ("provisioning-runbook.md", "manual-creation.md", "cleanup-prefix.md"):
            text = (ROOT / "docs" / document).read_text()
            blocks = [part.split("```", 1)[0] for part in text.split("```bash\n")[1:]]
            for index, block in enumerate(blocks):
                with self.subTest(document=document, block=index):
                    result = subprocess.run(["bash", "-n"], input=block, text=True, capture_output=True)
                    self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()

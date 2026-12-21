import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
CONVERTER = ROOT / "scripts" / "yaml_to_tfvars.py"
TERRAFORM = os.environ.get("TF", "terraform")


class YamlInputTests(unittest.TestCase):
    def convert(self, directory, yaml, prefix="test"):
        source = directory / "input.yaml"
        output = directory / "inputs.tfvars.json"
        source.write_text(yaml)
        result = subprocess.run(
            ["python3", str(CONVERTER), str(source), str(output), prefix],
            text=True, capture_output=True,
        )
        return result, output

    def test_yaml_types_and_permissions(self):
        with tempfile.TemporaryDirectory() as tmp:
            result, output = self.convert(Path(tmp), """
prefix: test
aws_region: us-east-1
create_bastion: true
bastion_http01_enabled: false
bastion_ssh_private_key_file: null
bastion_ssh_allowed_cidrs: [203.0.113.10/32]
tags: {Owner: team}
""")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(output.read_text()), {
                "prefix": "test", "aws_region": "us-east-1", "create_bastion": True,
                "bastion_http01_enabled": False, "bastion_ssh_private_key_file": None,
                "bastion_ssh_allowed_cidrs": ["203.0.113.10/32"], "tags": {"Owner": "team"},
            })
            self.assertEqual(output.stat().st_mode & 0o777, 0o600)

    def test_bad_inputs_fail_without_output(self):
        for yaml in (
            "prefix: different\n",
            "prefix: test\nbastion_http01_enabld: true\n",
            "prefix: [unterminated\n",
            "- not-a-mapping\n",
            "prefix: test\n---\nprefix: other\n",
        ):
            with self.subTest(yaml=yaml), tempfile.TemporaryDirectory() as tmp:
                result, output = self.convert(Path(tmp), yaml)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(output.exists())

    def test_yaml_plan_rejects_auto_loaded_variable_files(self):
        names = (
            "terraform.tfvars", "terraform.tfvars.json", "other.auto.tfvars",
            "other.auto.tfvars.json", ".hidden.auto.tfvars", ".hidden.auto.tfvars.json",
        )
        for name in names:
            with self.subTest(name=name), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                shutil.copytree(ROOT / "scripts", root / "scripts")
                source = root / "input.yaml"
                source.write_text("prefix: test\n")
                (root / name).write_text("")
                trace = root / "terraform-called"
                fake = root / "fake-terraform"
                fake.write_text(f"#!/bin/sh\ntouch '{trace}'\nexit 1\n")
                fake.chmod(0o700)
                env = {
                    **os.environ, "TF": str(fake), "PREFIX": "test",
                    "YAML_CONFIG": str(source), "PLAN_FILE": str(root / "test.plan"),
                }
                result = subprocess.run(
                    ["bash", str(root / "scripts" / "tf-wrap.sh"), "plan"],
                    cwd=root, env=env, text=True, capture_output=True,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(name, result.stderr)
                self.assertIn("automatically loaded Terraform variable files", result.stderr)
                self.assertFalse(trace.exists())

    def test_make_plan_and_apply_use_saved_plan(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            source = directory / "input.yaml"
            source.write_text("prefix: test\nbastion_http01_enabled: false\n")
            plan = directory / "saved.plan"
            trace = directory / "trace.jsonl"
            fake = directory / "fake-terraform"
            terraform = shutil.which(TERRAFORM)
            self.assertIsNotNone(terraform)
            fake.write_text("""#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
if "console" in args:
    os.execv(os.environ["REAL_TERRAFORM"], [os.environ["REAL_TERRAFORM"], *args])
if "show" in args and "-json" in args:
    print(json.dumps({"variables": {"prefix": {"value": "test"}}}))
    sys.exit(0)
with open(os.environ["TRACE"], "a") as out:
    if "plan" in args:
        vararg = next(arg for arg in args if arg.startswith("-var-file="))
        varpath = vararg.split("=", 1)[1]
        out.write(json.dumps({"action": "plan", "values": json.load(open(varpath)), "varpath": varpath}) + "\\n")
        open(next(arg.split("=", 1)[1] for arg in args if arg.startswith("-out=")), "w").write("saved")
    elif "apply" in args:
        out.write(json.dumps({"action": "apply", "args": args}) + "\\n")
if "workspace" in args and "show" in args:
    print(os.environ.get("TEST_WORKSPACE", "test"))
if "workspace" in args and "select" in args and os.environ.get("MISSING_WORKSPACE"):
    sys.exit(1)
""")
            fake.chmod(0o700)
            env = {**os.environ, "TF": str(fake), "REAL_TERRAFORM": terraform, "TRACE": str(trace)}
            base = ["make", "-s", "PREFIX=test", f"PLAN_FILE={plan}"]
            result = subprocess.run(
                base + [f"YAML_CONFIG={source}", "plan"], cwd=ROOT, env=env, text=True, capture_output=True,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            source.write_text("prefix: test\nbastion_http01_enabled: true\n")
            result = subprocess.run(base + ["apply"], cwd=ROOT, env=env, text=True, capture_output=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            events = [json.loads(line) for line in trace.read_text().splitlines()]
            self.assertFalse(events[0]["values"]["bastion_http01_enabled"])
            self.assertFalse(Path(events[0]["varpath"]).exists())
            self.assertEqual(events[1]["action"], "apply")
            self.assertIn(str(plan), events[1]["args"])
            self.assertFalse(any(arg.startswith("-var-file=") for arg in events[1]["args"]))

            missing_workspace = subprocess.run(
                base + ["apply"], cwd=ROOT, env={**env, "TEST_WORKSPACE": "other", "MISSING_WORKSPACE": "1"},
                text=True, capture_output=True,
            )
            self.assertNotEqual(missing_workspace.returncode, 0)
            self.assertIn("workspace does not exist", missing_workspace.stderr)
            self.assertEqual(len(trace.read_text().splitlines()), 2)

            repeated = subprocess.run(
                base + [f"YAML_CONFIG={source}", "plan"], cwd=ROOT, env=env, text=True, capture_output=True,
            )
            self.assertNotEqual(repeated.returncode, 0)
            self.assertIn("already exists", repeated.stderr)
            for action in ("apply", "destroy"):
                rejected = subprocess.run(
                    base + [f"YAML_CONFIG={source}", action], cwd=ROOT, env=env, text=True, capture_output=True,
                )
                self.assertNotEqual(rejected.returncode, 0)
                self.assertIn("supported for make plan only", rejected.stderr)

    def test_saved_plan_prefix_is_checked_before_workspace_selection(self):
        cases = (
            ("matching", '{"variables":{"prefix":{"value":"test"}}}', 0, None),
            ("mismatch", '{"variables":{"prefix":{"value":"other"}}}', 0,
             "Saved plan prefix does not match PREFIX"),
            ("missing", '{"variables":{}}', 0, "missing or malformed prefix"),
            ("null", '{"variables":{"prefix":{"value":null}}}', 0, "missing or malformed prefix"),
            ("non-string", '{"variables":{"prefix":{"value":42}}}', 0, "missing or malformed prefix"),
            ("invalid-json", 'sensitive-value', 0, "missing or malformed prefix"),
            ("show-failed", 'sensitive-value', 1, "Cannot inspect saved plan"),
        )
        for name, output, show_exit, error in cases:
            with self.subTest(name=name), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                shutil.copytree(ROOT / "scripts", root / "scripts")
                plan = root / "saved.plan"
                plan.write_text("saved")
                trace = root / "trace"
                fake = root / "fake-terraform"
                fake.write_text("""#!/usr/bin/env python3
import os, sys
args = sys.argv[1:]
with open(os.environ["TRACE"], "a") as out:
    out.write(" ".join(args[1:]) + "\\n")
if "show" in args and "-json" in args:
    print(os.environ["SHOW_OUTPUT"])
    print("sensitive-value", file=sys.stderr)
    sys.exit(int(os.environ["SHOW_EXIT"]))
if "workspace" in args and "show" in args:
    print("other")
""")
                fake.chmod(0o700)
                env = {
                    **os.environ, "TF": str(fake), "PREFIX": "test", "PLAN_FILE": str(plan),
                    "TRACE": str(trace), "SHOW_OUTPUT": output, "SHOW_EXIT": str(show_exit),
                }
                result = subprocess.run(
                    ["bash", str(root / "scripts" / "tf-wrap.sh"), "apply"],
                    cwd=root, env=env, text=True, capture_output=True,
                )
                calls = trace.read_text()
                self.assertNotIn("sensitive-value", result.stdout + result.stderr)
                if error:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(error, result.stderr)
                    self.assertNotIn("workspace", calls)
                    self.assertNotIn("apply", calls)
                else:
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertIn("workspace select test", calls)
                    self.assertIn("apply " + str(plan), calls)


if __name__ == "__main__":
    unittest.main()

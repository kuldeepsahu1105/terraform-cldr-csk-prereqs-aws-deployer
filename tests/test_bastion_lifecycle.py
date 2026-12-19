import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class BastionLifecycleTests(unittest.TestCase):
    def exercise(self, changes, replace=False, initial=None):
        destructive = changes.get("create_bastion") is False or replace
        variables = {
            "prefix": "test",
            "aws_region": "us-east-1",
            "common_tags": {},
            "route53_hosted_zone_arns": [],
            "vpc_id": "vpc-00000000000000000",
            "public_subnet_id": "subnet-00000000000000000",
            "intra_cluster_security_group_id": "sg-00000000000000000",
            "root_path": ".",
            "create_bastion": True,
            "bastion_instance_type": "t3.medium",
            "bastion_use_eip": False,
            "bastion_image_name": "ubuntu-*",
            "bastion_image_owner": "099720109477",
            "bastion_ssh_allowed_cidrs": [],
            "bastion_include_current_ip": False,
            "bastion_operator_public_ip": "",
            "bastion_enable_ssm": True,
            "bastion_ssm_only": True,
            "bastion_require_imdsv2": False,
            "bastion_imds_hop_limit": 1,
            "install_ccf_dns_scripts": False,
            "ccf_dns_install_user": "auto",
        }
        variables.update(initial or {})
        terraform = os.environ.get("TF", "terraform")
        providers = ROOT / ".terraform" / "providers"
        self.assertTrue(providers.is_dir(), "Run terraform init before the offline lifecycle tests.")
        changed_variables = "\n".join(f"{key} = {json.dumps(value)}" for key, value in changes.items())
        fixture = """
mock_provider "aws" {
  mock_data "aws_ami" {
    defaults = { id = "ami-00000000000000001" }
  }
}
mock_provider "tls" {}
mock_provider "local" {}
mock_provider "null" {}
mock_provider "external" {}
variables {
VARIABLES
}
run "create" {
  command = apply
  module { source = "./modules/bastion" }
}
run "exercise" {
  command = plan
  module { source = "./modules/bastion" }
PLAN_OPTIONS
  variables {
CHANGES
  }
  override_data {
    target = data.aws_ami.bastion[0]
    values = { id = "ami-00000000000000002" }
  }
ASSERTIONS
}
""".replace("VARIABLES", "\n".join(f"{key} = {json.dumps(value)}" for key, value in variables.items()))
        fixture = fixture.replace(
            "PLAN_OPTIONS", "plan_options { replace = [aws_instance.bastion[0]] }" if replace else "",
        ).replace("CHANGES", changed_variables).replace(
            "ASSERTIONS",
            "" if destructive else """
  assert {
    condition = data.aws_ami.bastion[0].id == "ami-00000000000000002" && aws_instance.bastion[0].ami == "ami-00000000000000001"
    error_message = "A newly discovered AMI must not replace the populated bastion."
  }
""",
        )
        if not destructive and any(key in changes for key in (
            "bastion_image_name", "bastion_apt_archive_mirrors", "bastion_apt_security_mirrors",
        )):
            fixture = fixture.replace(
                '    error_message = "A newly discovered AMI must not replace the populated bastion."',
                '    error_message = "A newly discovered AMI must not replace the populated bastion."\n'
                '  }\n  assert {\n'
                '    condition = aws_instance.bastion[0].user_data_base64 != local.bastion_user_data_base64\n'
                '    error_message = "New bootstrap versions must not update a populated bastion."',
            )
        with tempfile.TemporaryDirectory(prefix="bastion-lifecycle-") as directory:
            checkout = Path(directory) / "source"
            shutil.copytree(
                ROOT, checkout,
                ignore=shutil.ignore_patterns(".git", ".terraform", "*.tfstate*", "__pycache__"),
            )
            (checkout / "tests" / "bastion_lifecycle.tftest.hcl").write_text(fixture)
            env = {**os.environ, "CHECKPOINT_DISABLE": "1", "AWS_EC2_METADATA_DISABLED": "true", "TF_IN_AUTOMATION": "1"}
            initialized = subprocess.run(
                [terraform, "init", "-backend=false", "-input=false", "-lockfile=readonly", f"-plugin-dir={providers}", "-no-color"],
                cwd=checkout, env=env, capture_output=True, text=True, timeout=120,
            )
            self.assertEqual(initialized.returncode, 0, initialized.stdout + initialized.stderr)
            result = subprocess.run(
                [terraform, "test", "-filter=tests/bastion_lifecycle.tftest.hcl", "-json"],
                cwd=checkout, env=env, capture_output=True, text=True, timeout=120,
            )
            events = [json.loads(line) for line in result.stdout.splitlines() if line.strip()]
            runs = {
                event["test_run"]["run"]: event["test_run"]["status"]
                for event in events
                if event.get("type") == "test_run" and event["test_run"]["progress"] == "complete"
            }
            self.assertEqual(runs.get("create"), "pass", result.stdout + result.stderr)
            self.assertEqual(runs.get("exercise"), "error" if destructive else "pass", result.stdout + result.stderr)
            errors = [
                event["diagnostic"] for event in events
                if event.get("type") == "diagnostic" and event["diagnostic"]["severity"] == "error"
            ]
            if not destructive:
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(errors, [], result.stdout)
                return
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertTrue(errors, result.stdout)
            for error in errors:
                self.assertEqual(error["summary"], "Instance cannot be destroyed", result.stdout)
                self.assertIn("prevent_destroy", error["detail"])

    def test_newly_published_ami_preserves_existing_bastion(self):
        self.exercise({})

    def test_ubuntu_2604_and_new_bootstrap_preserve_existing_bastion(self):
        self.exercise({"bastion_image_name": "ubuntu-resolute-26.04-server-*"})

    def test_mirror_overrides_preserve_existing_bastion(self):
        self.exercise({
            "bastion_apt_archive_mirrors": ["https://approved-archive.example/ubuntu"],
            "bastion_apt_security_mirrors": ["https://approved-security.example/ubuntu"],
        })

    def test_explicit_replacement_is_blocked(self):
        self.exercise({}, replace=True)

    def test_http_optout_preserves_existing_bastion(self):
        self.exercise({"bastion_enable_http": False}, initial={"bastion_enable_http": True})

    def test_disabling_existing_bastion_is_blocked(self):
        self.exercise({"create_bastion": False})


if __name__ == "__main__":
    unittest.main()

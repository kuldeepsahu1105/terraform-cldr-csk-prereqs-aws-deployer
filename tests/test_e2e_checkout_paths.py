import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class E2ECheckoutPathsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.home = self.root / "home"
        self.tf_root = self.root / "prereqs"
        (self.tf_root / "scripts/lib").mkdir(parents=True)
        shutil.copy(ROOT / "scripts/lib/common.sh", self.tf_root / "scripts/lib/common.sh")

    def tfvars(self, root):
        path = root / "config/terraform.tfvars.test"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text('prefix = "test"\n')
        return path

    def resolve(self, override=None):
        env = os.environ.copy()
        env["HOME"] = str(self.home)
        env.pop("AWC_E2E_ROOT", None)
        if override is not None:
            env["AWC_E2E_ROOT"] = str(override)
        return subprocess.run(
            ["bash", "-c", 'source "$1"; resolve_tfvars test', "_",
             str(self.tf_root / "scripts/lib/common.sh")],
            env=env, text=True, capture_output=True, check=False,
        )

    def test_override_then_new_checkout_then_legacy(self):
        override = self.root / "custom checkout"
        custom = self.tfvars(override)
        new = self.tfvars(self.home / "cldr-awc-aws-e2e-automation")
        old = self.tfvars(self.home / "cldr-awc-e2e-automation")

        result = self.resolve(override)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(str(custom), result.stderr)
        custom.unlink()
        result = self.resolve(override)
        self.assertIn(str(new), result.stderr)
        new.unlink()
        result = self.resolve(override)
        self.assertIn(str(old), result.stderr)
        old.unlink()
        result = self.resolve(override)
        self.assertIn("run: make init-config PREFIX=test", result.stderr)

    def test_local_tfvars_take_precedence(self):
        self.tfvars(self.home / "cldr-awc-aws-e2e-automation")
        local = self.tf_root / "terraform.tfvars.test"
        local.write_text('prefix = "test"\n')
        result = self.resolve()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), str(local))


if __name__ == "__main__":
    unittest.main()

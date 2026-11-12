"""Tests for bastion-wide virtual environment activation."""
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile
import unittest
import venv


ROOT = Path(__file__).resolve().parents[1]
TEMPLATE = (ROOT / "files/bastion-csk-installer-prereqs.sh.tftpl").read_text()


class BastionVenvTests(unittest.TestCase):
    def test_interactive_activation_and_existing_environment(self):
        profile = re.search(
            r"cat > /etc/profile\.d/csk-venv\.sh <<'EOF'\n(.*?)\nEOF",
            TEMPLATE, re.S,
        ).group(1).replace("$${", "${")
        bashrc = re.search(
            r"cat >> /etc/bash\.bashrc <<'EOF'\n(.*?)\nEOF",
            TEMPLATE, re.S,
        ).group(1)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            environment = root / "csk-venv"
            venv.create(environment)
            hook = root / "csk-venv.sh"
            hook.write_text(profile.replace("/opt/csk-venv", str(environment)))
            bashrc = bashrc.replace("/etc/profile.d/csk-venv.sh", str(hook))
            script = bashrc + "\nprintf 'VENV=%s\\n' \"${VIRTUAL_ENV:-}\"\n"
            for interactive, current, expected in (
                (True, "", str(environment)),
                (True, "/already/active", "/already/active"),
                (False, "", ""),
            ):
                with self.subTest(interactive=interactive, current=current):
                    result = subprocess.run(
                        ["bash", "--noprofile", "--norc", "-ic" if interactive else "-c", script],
                        env={**os.environ, "VIRTUAL_ENV": current},
                        capture_output=True, text=True, check=True,
                    )
                    self.assertIn(f"VENV={expected}\n", result.stdout)

    def test_prompt_prefix_survives_bashrc_reset_once(self):
        block = re.search(
            r"# csk-venv prompt\n(.*?)\nEOF", TEMPLATE, re.S,
        ).group(1).replace("$${", "${")
        for venv_value, ps1, expected in (
            ("/opt/csk-venv", "user@host$ ", "(csk-venv) user@host$ "),
            ("/opt/csk-venv", "(csk-venv) user@host$ ", "(csk-venv) user@host$ "),
            ("", "user@host$ ", "user@host$ "),
        ):
            with self.subTest(venv=venv_value, ps1=ps1):
                result = subprocess.run(
                    ["bash", "--noprofile", "--norc", "-c",
                     f"PS1={shlex.quote(ps1)}\n" + block + '\nprintf "%s" "$PS1"'],
                    env={**os.environ, "VIRTUAL_ENV": venv_value},
                    capture_output=True, text=True, check=True,
                )
                self.assertEqual(result.stdout, expected)
        self.assertIn("for rc in /etc/skel/.bashrc /root/.bashrc /home/ubuntu/.bashrc", TEMPLATE)

    def test_permissions_allow_other_users_to_traverse_and_execute(self):
        permissions = re.search(
            r'(^chmod -R u=rwX,g=rwX,o=rX .*?\n^find .*? -type d -exec chmod g\+s \{\} \+)',
            TEMPLATE, re.M,
        ).group(1).replace("$${", "${")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "venv"
            bin_dir = root / "bin"
            bin_dir.mkdir(parents=True)
            executable = bin_dir / "python"
            executable.write_text("")
            executable.chmod(0o700)
            plain_file = root / "config"
            plain_file.write_text("")
            plain_file.chmod(0o600)
            subprocess.run(
                ["bash", "-c", permissions], env={**os.environ, "VENV_DIR": str(root)}, check=True,
            )
            self.assertEqual(root.stat().st_mode & 0o2777, 0o2775)
            self.assertEqual(bin_dir.stat().st_mode & 0o2777, 0o2775)
            self.assertEqual(executable.stat().st_mode & 0o777, 0o775)
            self.assertEqual(plain_file.stat().st_mode & 0o777, 0o664)


if __name__ == "__main__":
    unittest.main()

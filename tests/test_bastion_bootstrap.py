"""Offline checks for bastion bootstrap rendering, size, and readiness."""
import base64
import gzip
import json
import os
import re
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "modules/bastion/main.tf").read_text()


def hcl_string(value):
    return json.dumps(value.replace("${", "$${").replace("%{", "%%{"))


def console(expression, directory):
    result = subprocess.run(
        ["terraform", f"-chdir={directory}", "console", "-no-color"],
        input=f"jsonencode({expression})\n",
        text=True,
        capture_output=True,
        check=True,
        env={**os.environ, "CHECKPOINT_DISABLE": "1"},
    )
    return json.loads(json.loads(result.stdout.strip()))


def tool_versions():
    versions = re.search(r'bastion_tool_versions\s*=\s*(\{.*?\n  \})', SOURCE, re.S).group(1)
    return re.sub(r'(?<=")\s+(?=\w+\s*=)', ", ", versions).replace("\n", " ")


class BastionBootstrapTests(unittest.TestCase):
    def test_selected_ubuntu_release_uses_venv_pip_without_global_pip_or_redundant_refresh(self):
        template = ROOT / "files/bastion-csk-installer-prereqs.sh.tftpl"
        for release, version in (("resolute-26.04", "2.20.11"), ("noble-24.04", "2.17.8")):
            with self.subTest(release=release), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                versions = tool_versions().replace("var.bastion_image_name", hcl_string(f"ubuntu-{release}-server-*"))
                script = console(
                    f"templatefile({hcl_string(str(template))}, merge({versions}, {{ccf_dns_install_script = \"\"}}))",
                    directory,
                )
                preparation = re.search(r'log "=== 1\. System Preparation ==="\n(.*?)\n# =+', script, re.S).group(1)
                assignment = re.search(r'^ANSIBLE_CORE_VERSION=.*$', script, re.M).group()
                install = re.search(r'log "=== 3\. Install Ansible Core ==="\n(.*?)\n# =+', script, re.S).group(1)
                apt = root / "apt-get"
                apt.write_text('#!/bin/sh\nprintf "apt-get %s\\n" "$*" >> "$CALLS"\n')
                apt.chmod(0o755)
                (root / "bin").mkdir()
                pip = root / "bin/pip"
                pip.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$CALLS"\n')
                pip.chmod(0o755)
                calls = root / "calls"
                subprocess.run(
                    ["bash", "-eu", "-c", preparation + "\n" + assignment + "\n" + install],
                    env={**os.environ, "PATH": f"{directory}:{os.environ['PATH']}",
                         "VENV_DIR": directory, "CALLS": str(calls)}, check=True,
                )
                self.assertEqual(calls.read_text().splitlines(),
                                 ["apt-get install -y --no-install-recommends "
                                  "python3-venv ca-certificates curl gnupg unzip git jq",
                                  f"install ansible-core=={version}", "install netaddr"])

    def test_final_repository_refresh_marks_fresh_metadata_only_after_success(self):
        template = ROOT / "files/bastion-csk-installer-prereqs.sh.tftpl"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            versions = tool_versions().replace("var.bastion_image_name", hcl_string("ubuntu-resolute-26.04-server-*"))
            script = console(
                f"templatefile({hcl_string(str(template))}, merge({versions}, {{ccf_dns_install_script = \"\"}}))",
                directory,
            )
            refresh = script.split("> /etc/apt/sources.list.d/caddy-stable.list\n", 1)[1].split(
                "apt-get install -y caddy\n", 1)[0]
            refresh = refresh.replace("/var/lib/apt/periodic", str(root / "periodic"))
            apt = root / "apt-get"
            apt.write_text('#!/bin/sh\nprintf "%s\\n" "$*" > "$CALLS"\nexit "$APT_EXIT"\n')
            apt.chmod(0o755)
            for status in (100, 0):
                with self.subTest(status=status):
                    result = subprocess.run(
                        ["bash", "-eu", "-c", refresh], capture_output=True, text=True,
                        env={**os.environ, "PATH": f"{root}:{os.environ['PATH']}",
                             "APT_EXIT": str(status), "CALLS": str(root / "calls")},
                    )
                    self.assertEqual(result.returncode, status, result.stderr)
                    self.assertEqual((root / "periodic/update-success-stamp").is_file(), status == 0)
                    self.assertIn("APT::Update::Error-Mode=any", (root / "calls").read_text())

    def test_aws_cli_v2_is_installed_during_logged_bootstrap(self):
        template = (ROOT / "files/bastion-csk-installer-prereqs.sh.tftpl").read_text()
        install_step = template.index('log "=== Install AWS CLI v2 ==="')
        complete_step = template.index('log "=== Provisioning complete ==="')
        self.assertLess(install_step, complete_step)
        self.assertIn("amd64) AWSCLI_ARCH=x86_64", template)
        self.assertIn("arm64) AWSCLI_ARCH=aarch64", template)
        self.assertIn(
            '"$${AWSCLI_TMP_DIR}/aws/install" --install-dir /usr/local/aws-cli --bin-dir /usr/local/bin --update',
            template,
        )
        self.assertIn('aws --version', template[install_step:complete_step])

    def test_rendered_payloads_and_size_guard(self):
        versions = tool_versions().replace("var.bastion_image_name", hcl_string("ubuntu-resolute-26.04-server-*"))
        files = re.sub(r"\s+", " ", re.search(r"ccf_dns_files\s*=\s*(\[.*?\n  \])", SOURCE, re.S).group(1))
        commands = re.sub(r"\s+", " ", re.search(
            r'ccf_dns_file_install_commands\s*=\s*(join\("\\n", \[.*?\n  \]\))', SOURCE, re.S
        ).group(1))
        block = textwrap.dedent(re.search(
            r"ccf_dns_install_script\s*=.*?<<-EOT\n(.*?)\n  EOT", SOURCE, re.S
        ).group(1)) + "\n"
        guard = re.search(r"condition\s*=\s*(length\(local\.bastion_user_data_base64\).*21848.*)", SOURCE).group(1)
        template = ROOT / "files/bastion-csk-installer-prereqs.sh.tftpl"
        with tempfile.TemporaryDirectory() as directory:
            for user, home, enabled in (
                ("ubuntu", "/home/ubuntu", False),
                ("ubuntu", "/home/ubuntu", True),
                ("root", "/root", True),
                ("ec2-user", "/home/ec2-user", True),
            ):
                with self.subTest(user=user, enabled=enabled):
                    install_dir = home + "/ccf-dns"
                    cmd_expr = commands.replace("local.ccf_dns_files", files).replace(
                        "local.ccf_dns_install_dir", hcl_string(install_dir)
                    ).replace("var.root_path", hcl_string(str(ROOT)))
                    install_commands = console(cmd_expr, directory)
                    install = block.replace("${local.ccf_dns_install_user}", user).replace(
                        "${local.ccf_dns_install_dir}", install_dir
                    ).replace("${local.ccf_dns_file_install_commands}", install_commands).replace("$${", "${")
                    expression = (
                        f"templatefile({hcl_string(str(template))}, merge({versions}, "
                        f"{{ccf_dns_install_script = {hcl_string(install if enabled else '')}}}))"
                    )
                    script = console(expression, directory)
                    subprocess.run(["bash", "-n"], input=script, text=True, check=True)
                    encoded = console(f"base64gzip({expression})", directory)
                    compressed = base64.b64decode(encoded)
                    self.assertEqual(gzip.decompress(compressed).decode(), script)
                    self.assertLessEqual(len(compressed), 16384)
                    self.assertTrue(console(guard.replace("local.bastion_user_data_base64", hcl_string(encoded)), directory))
                    self.assertEqual("=== Install CCF DNS toolkit ===" in script, enabled)

            for size in (16383, 16384, 16385, 16386, 16387):
                with self.subTest(bytes=size):
                    encoded = (
                        f'base64encode(format("%s%s", join("", [for i in range({size // 1024}) : '
                        'join("", [for j in range(1024) : "x"])]), '
                        f'join("", [for j in range({size % 1024}) : "x"])))'
                    )
                    result = console(guard.replace("local.bastion_user_data_base64", encoded), directory)
                    self.assertEqual(result, size <= 16384)

    def test_readiness_propagates_cloud_init_and_aws_failures(self):
        inline = re.search(r'provisioner "remote-exec"\s*\{\s*inline\s*=\s*\[(.*?)\n\s*\]', SOURCE, re.S).group(1)
        commands = [json.loads(item) for item in re.findall(r'^\s*("(?:\\.|[^"\\])*")\s*,?\s*$', inline, re.M)]
        self.assertEqual(len(commands), 2)
        self.assertIn("if ! command -v aws", commands[1])
        self.assertIn("sudo bash -c 'set -euxo pipefail", commands[1])
        self.assertIn("--retry 5 --retry-all-errors", commands[1])
        self.assertIn("AWSCLI_TMP_DIR/aws/install", commands[1])
        self.assertTrue(commands[1].endswith("command -v aws && aws --version"))
        script = "\n".join(commands).replace("$${", "${") + "\n"
        with tempfile.TemporaryDirectory() as directory:
            for name in ("cloud-init", "aws"):
                path = Path(directory, name)
                path.write_text(f'#!/bin/sh\nprintf "%s\\n" {name} >> "$CALLS"\nexit "${{{name.upper().replace("-", "_")}_EXIT}}"\n')
                path.chmod(0o755)
            for cloud_status, aws_status in ((0, 0), (1, 0), (2, 0), (0, 7)):
                with self.subTest(cloud_status=cloud_status, aws_status=aws_status):
                    calls = Path(directory, "calls")
                    calls.write_text("")
                    result = subprocess.run(
                        ["/bin/sh"], input=script, text=True, capture_output=True,
                        env={**os.environ, "PATH": f"{directory}:{os.environ['PATH']}", "CALLS": str(calls),
                             "CLOUD_INIT_EXIT": str(cloud_status), "AWS_EXIT": str(aws_status)},
                    )
                    self.assertEqual(result.returncode, cloud_status or aws_status)
                    self.assertEqual(calls.read_text().splitlines(), ["cloud-init"] if cloud_status else ["cloud-init", "aws"])


if __name__ == "__main__":
    unittest.main()

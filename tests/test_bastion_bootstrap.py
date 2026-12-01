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
APT_ARGUMENTS = ("-o Acquire::Retries=2 -o Acquire::http::Timeout=30 "
                 "-o Acquire::https::Timeout=30 -o DPkg::Lock::Timeout=300 ")


def apt_options(script):
    return re.search(r"^APT_OPTIONS=\(\n.*?^\)", script, re.M | re.S).group() + "\n"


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
    def test_archive_configuration_preserves_custom_sources_and_is_idempotent(self):
        template = ROOT / "files/bastion-csk-installer-prereqs.sh.tftpl"
        for release in ("resolute-26.04", "noble-24.04"):
            with self.subTest(release=release), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                versions = tool_versions().replace("var.bastion_image_name", hcl_string(f"ubuntu-{release}-server-*"))
                script = console(
                    f"templatefile({hcl_string(str(template))}, merge({versions}, {{ccf_dns_install_script = \"\"}}))",
                    directory,
                )
                step = script.split('log "=== Configure Ubuntu archive downloads ==="\n', 1)[1].split(
                    "sudo install -m 0755", 1)[0].replace("/etc/apt", str(root / "apt"))
                (root / "apt/sources.list.d").mkdir(parents=True)
                (root / "apt/apt.conf.d").mkdir()
                legacy = root / "apt/sources.list"
                legacy.write_text(
                    "deb [signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] "
                    "http://us-east-2.ec2.archive.ubuntu.com/ubuntu/ noble main universe\n"
                    "deb https://custom.example/ubuntu noble main\n"
                    "deb http://security.ubuntu.com/ubuntu noble-security main\n"
                )
                deb822 = root / "apt/sources.list.d/ubuntu.sources"
                deb822.write_text(
                    "Types: deb\nURIs: https://eu-west-1.ec2.archive.ubuntu.com/ubuntu\n"
                    "Suites: resolute resolute-updates resolute-backports\nComponents: main universe\n"
                    "Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg\n"
                    "\nTypes: deb\nURIs: http://security.ubuntu.com/ubuntu/\n"
                    "Suites: resolute-security\nComponents: main universe\n"
                    "Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg\n"
                )
                custom = root / "apt/sources.list.d/custom.list"
                custom_contents = (
                    "deb https://download.docker.com/linux/ubuntu resolute stable\n"
                    "deb https://us-east-2.ec2.archive.ubuntu.com/ubuntu-custom resolute main\n"
                    "deb http://security.ubuntu.com/ubuntu-custom resolute-security main\n"
                    "deb http://custom.example/ubuntu resolute-security main\n"
                )
                custom.write_text(custom_contents)
                # BSD sed on macOS requires an explicit backup suffix; Linux sed does not.
                sed_shim = 'sed(){ command sed "$@"; }\n'
                if os.uname().sysname == "Darwin":
                    sed_shim = 'sed(){ command sed -E -i "" "${@:3}"; }\n'
                command = 'sudo(){ "$@"; }\nlog(){ :; }\n' + sed_shim + step
                for run in range(2):
                    result = subprocess.run(
                        ["bash", "-euo", "pipefail", "-c", command],
                        text=True, capture_output=True, timeout=10,
                    )
                    self.assertEqual(result.returncode, 0, result.stderr)
                    contents = {path: path.read_text() for path in (legacy, deb822, custom)}
                    if run:
                        self.assertEqual(contents, first_contents)
                    first_contents = contents
                self.assertIn("https://archive.ubuntu.com/ubuntu noble main universe", legacy.read_text())
                self.assertIn("URIs: https://archive.ubuntu.com/ubuntu\n", deb822.read_text())
                self.assertIn("Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg", deb822.read_text())
                self.assertIn("https://security.ubuntu.com/ubuntu noble-security main", legacy.read_text())
                self.assertIn("URIs: https://security.ubuntu.com/ubuntu\nSuites: resolute-security",
                              deb822.read_text())
                self.assertEqual(custom.read_text(), custom_contents)
                config = (root / "apt/apt.conf.d/99csk-bootstrap-indexes").read_text()
                self.assertIn('Acquire::Languages "none";', config)
                self.assertIn('Acquire::IndexTargets::deb::DEP-11::DefaultEnabled "false";', config)
                self.assertIn('Acquire::IndexTargets::deb::CNF::DefaultEnabled "false";', config)
                self.assertNotRegex(config, r"AllowInsecure|AllowUnauthenticated|Check-Valid-Until|::Packages")

    def test_archive_configuration_failure_stops_before_package_refresh(self):
        template = ROOT / "files/bastion-csk-installer-prereqs.sh.tftpl"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            versions = tool_versions().replace("var.bastion_image_name", hcl_string("ubuntu-resolute-26.04-server-*"))
            script = console(
                f"templatefile({hcl_string(str(template))}, merge({versions}, {{ccf_dns_install_script = \"\"}}))",
                directory,
            )
            step = script.split('log "=== Configure Ubuntu archive downloads ==="\n', 1)[1].split(
                "sudo install -m 0755", 1)[0].replace("/etc/apt", str(root / "apt"))
            (root / "apt").mkdir()
            (root / "apt/apt.conf.d").mkdir()
            sed_shim = ""
            if os.uname().sysname == "Darwin":
                sed_shim = 'sed(){ command sed -E -i "" "${@:3}"; }\n'
            for failure in ("grep", "sed", "tee"):
                with self.subTest(failure=failure):
                    (root / "apt/sources.list").write_text(
                        "deb http://us-east-2.ec2.archive.ubuntu.com/ubuntu resolute main\n")
                    result = subprocess.run(
                        ["bash", "-euo", "pipefail", "-c",
                         'sudo(){ "$@"; }\nlog(){ :; }\n' + sed_shim +
                         f'{failure}(){{ return 7; }}\n' + step +
                         '\nprintf refreshed > "$MARKER"\n'],
                        env={**os.environ, "MARKER": str(root / "refreshed")},
                        text=True, capture_output=True, timeout=10,
                    )
                    self.assertEqual(result.returncode, 7, result.stderr)
                    self.assertFalse((root / "refreshed").exists())

    def test_podman_retains_runtime_without_build_and_checkpoint_recommendations(self):
        template = ROOT / "files/bastion-csk-installer-prereqs.sh.tftpl"
        for release in ("resolute-26.04", "noble-24.04"):
            with self.subTest(release=release), tempfile.TemporaryDirectory() as directory:
                versions = tool_versions().replace("var.bastion_image_name", hcl_string(f"ubuntu-{release}-server-*"))
                script = console(
                    f"templatefile({hcl_string(str(template))}, merge({versions}, {{ccf_dns_install_script = \"\"}}))",
                    directory,
                )
                podman_step = script.split('log "=== Install Podman ==="\n', 1)[1].split("# ===", 1)[0]
                root = Path(directory)
                (root / "pasta-package").write_text(
                    '#!/bin/sh\nprintf "PASTA %s\\n" "$*"\nexit "${PASTA_EXIT:-0}"\n')
                result = subprocess.run(
                    ["bash", "-eu", "-c",
                     apt_options(script) + 'apt-get(){ printf "APT %s\\n" "$*"; '
                     'for package in "$@"; do if [[ "$package" == passt ]]; then '
                     '/bin/cp "$PACKAGE" "$BIN/pasta"; /bin/chmod +x "$BIN/pasta"; fi; done; }\n'
                     'podman(){ printf "PODMAN %s\\n" "$*"; }\n'
                     'getent(){ return 2; }\n' + podman_step],
                    capture_output=True, text=True, timeout=10,
                    env={**os.environ, "PATH": f"{directory}:/usr/bin:/bin",
                         "PACKAGE": str(root / "pasta-package"), "BIN": directory},
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                lines = result.stdout.splitlines()
                self.assertEqual(lines, [
                    "APT " + APT_ARGUMENTS + "install -y --no-install-recommends podman netavark aardvark-dns "
                    "uidmap slirp4netns fuse-overlayfs passt",
                    "PODMAN --version",
                    "PASTA --version",
                ])
                (root / "pasta").unlink()
                for command, expected_exit in (
                    ('apt-get(){ :; }\n', 127),
                    ('apt-get(){ /bin/cp "$PACKAGE" "$BIN/pasta"; /bin/chmod +x "$BIN/pasta"; }\n', 7),
                ):
                    with self.subTest(helper=expected_exit):
                        result = subprocess.run(
                            ["bash", "-eu", "-c", apt_options(script) + command +
                             'podman(){ :; }\ngetent(){ return 2; }\n' + podman_step],
                            capture_output=True, text=True, timeout=10,
                            env={**os.environ, "PATH": f"{directory}:/usr/bin:/bin",
                                 "PACKAGE": str(root / "pasta-package"), "BIN": directory, "PASTA_EXIT": "7"},
                        )
                        self.assertEqual(result.returncode, expected_exit, result.stderr)

    def test_existing_repository_prerequisites_skip_initial_apt_work(self):
        template = ROOT / "files/bastion-csk-installer-prereqs.sh.tftpl"
        for release in ("resolute-26.04", "noble-24.04"):
            with self.subTest(release=release), tempfile.TemporaryDirectory() as directory:
                versions = tool_versions().replace("var.bastion_image_name", hcl_string(f"ubuntu-{release}-server-*"))
                script = console(
                    f"templatefile({hcl_string(str(template))}, merge({versions}, {{ccf_dns_install_script = \"\"}}))",
                    directory,
                )
                preparation = script.split('log "=== Prepare APT repositories ==="\n', 1)[1].split(
                    'log "=== Configure Ubuntu archive downloads ==="', 1)[0]
                for installed in ("yes", "no", "error"):
                    with self.subTest(installed=installed):
                        result = subprocess.run(
                            ["bash", "-eu", "-c", apt_options(script) +
                             'dpkg-query(){ if [[ "$INSTALLED" == error ]]; then return 1; fi; '
                             '[[ "$INSTALLED" != yes ]] || printf "install ok installed"; }\n'
                             'sudo(){ "$@"; }\napt-get(){ printf "APT %s\\n" "$*"; }\nlog(){ :; }\n'
                             + preparation],
                            capture_output=True, text=True, timeout=10,
                            env={**os.environ, "INSTALLED": installed},
                        )
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertEqual(result.stdout.splitlines(), [] if installed == "yes" else [
                            "APT " + APT_ARGUMENTS + "update -o APT::Update::Error-Mode=any",
                            "APT " + APT_ARGUMENTS + "-y install --no-install-recommends ca-certificates curl gpg",
                        ])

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
                apt.write_text('''#!/bin/sh
printf "apt-get %s\\n" "$*" >> "$CALLS"
if [ "$APT_EXIT" != 0 ]; then exit "$APT_EXIT"; fi
for package in "$@"; do
  if [ "$package" = make ]; then
    /bin/cp "$MAKE_PACKAGE" "$MAKE_BIN"
    /bin/chmod +x "$MAKE_BIN"
  fi
done
''')
                apt.chmod(0o755)
                make = root / "make-package"
                make.write_text('#!/bin/sh\nprintf "make %s\\n" "$*" >> "$CALLS"\nexit "$MAKE_EXIT"\n')
                (root / "bin").mkdir()
                pip = root / "bin/pip"
                pip.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$CALLS"\n')
                pip.chmod(0o755)
                calls = root / "calls"
                for apt_exit, make_exit in ((0, 0), (100, 0), (0, 7)):
                    with self.subTest(apt_exit=apt_exit, make_exit=make_exit):
                        calls.write_text("")
                        (root / "make").unlink(missing_ok=True)
                        result = subprocess.run(
                            ["/bin/bash", "-eu", "-c",
                             apt_options(script) + preparation + "\n" + assignment + "\n" + install],
                            env={**os.environ, "PATH": directory, "VENV_DIR": directory,
                                 "CALLS": str(calls), "APT_EXIT": str(apt_exit), "MAKE_EXIT": str(make_exit),
                                 "MAKE_PACKAGE": str(make), "MAKE_BIN": str(root / "make")},
                            capture_output=True, text=True, timeout=10,
                        )
                        self.assertEqual(result.returncode, apt_exit or make_exit, result.stderr)
                        expected = ["apt-get " + APT_ARGUMENTS + "install -y --no-install-recommends "
                                    "python3-venv ca-certificates curl gnupg unzip git jq make"]
                        if not apt_exit:
                            expected.append("make --version")
                            if not make_exit:
                                expected.append(f"install ansible-core=={version} netaddr")
                        self.assertEqual(calls.read_text().splitlines(), expected)

    def test_combined_repository_refresh_marks_fresh_metadata_only_after_success(self):
        template = ROOT / "files/bastion-csk-installer-prereqs.sh.tftpl"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            versions = tool_versions().replace("var.bastion_image_name", hcl_string("ubuntu-resolute-26.04-server-*"))
            script = console(
                f"templatefile({hcl_string(str(template))}, merge({versions}, {{ccf_dns_install_script = \"\"}}))",
                directory,
            )
            refresh = script.split("> /etc/apt/sources.list.d/caddy-stable.list\n", 1)[1].split(
                'log "=== Install Docker ==="', 1)[0]
            refresh = refresh.replace("/var/lib/apt/periodic", str(root / "periodic"))
            refresh = refresh.replace('log "=== Refresh configured APT repositories ==="', "")
            apt = root / "apt-get"
            apt.write_text('#!/bin/sh\nprintf "%s\\n" "$*" > "$CALLS"\nexit "$APT_EXIT"\n')
            apt.chmod(0o755)
            for status in (100, 0):
                with self.subTest(status=status):
                    result = subprocess.run(
                        ["bash", "-eu", "-c", apt_options(script) + 'sudo(){ "$@"; }\n' + refresh], capture_output=True, text=True,
                        env={**os.environ, "PATH": f"{root}:{os.environ['PATH']}",
                             "APT_EXIT": str(status), "CALLS": str(root / "calls")},
                    )
                    self.assertEqual(result.returncode, status, result.stderr)
                    self.assertEqual((root / "periodic/update-success-stamp").is_file(), status == 0)
                    self.assertIn("APT::Update::Error-Mode=any", (root / "calls").read_text())

    def test_registered_repositories_share_one_refresh_without_optional_packages(self):
        template = ROOT / "files/bastion-csk-installer-prereqs.sh.tftpl"
        with tempfile.TemporaryDirectory() as rendering:
            versions = tool_versions().replace("var.bastion_image_name", hcl_string("ubuntu-resolute-26.04-server-*"))
            script = console(
                f"templatefile({hcl_string(str(template))}, merge({versions}, {{ccf_dns_install_script = \"\"}}))",
                rendering,
            )
        preparation = script.split('log "=== Prepare APT repositories ==="\n', 1)[1].split(
            'log "=== Install Docker ==="', 1)[0]
        for installed, status in (("yes", 0), ("no", 0), ("yes", 100), ("no", 100)):
            with self.subTest(installed=installed, status=status), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                (root / "apt/sources.list.d").mkdir(parents=True)
                (root / "apt/apt.conf.d").mkdir()
                (root / "apt/sources.list.d/ubuntu.sources").write_text(
                    "Types: deb\nURIs: http://us-east-2.ec2.archive.ubuntu.com/ubuntu\n"
                    "Suites: resolute\nComponents: main universe\n"
                    "Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg\n")
                (root / "os-release").write_text("VERSION_CODENAME=resolute\n")
                step = preparation.replace("/etc/apt", str(root / "apt")).replace(
                    "/usr/share/keyrings", str(root / "keyrings")).replace(
                    "/var/lib/apt/periodic", str(root / "periodic")).replace(
                    "/etc/os-release", str(root / "os-release"))
                sed_shim = ""
                if os.uname().sysname == "Darwin":
                    sed_shim = 'sed(){ command sed -E -i "" "${@:3}"; }\n'
                result = subprocess.run(
                    ["bash", "-euo", "pipefail", "-c", apt_options(script) +
                     re.search(r"^KUBECTL_MINOR=.*$", script, re.M).group() + "\n" + sed_shim + '''
log(){ :; }
sudo(){ "$@"; }
dpkg-query(){ [[ "$INSTALLED" != yes ]] || printf "install ok installed"; }
dpkg(){ echo amd64; }
curl(){ if [[ "${3:-}" == -o ]]; then echo key > "$4"; else echo fixture-repository; fi; }
gpg(){
  if [[ -e "${@: -1}" && " $* " != *" --yes "* ]]; then return 1; fi
  echo key > "${@: -1}"
}
apt-get(){
  printf "%s\\n" "$*" >> "$CALLS"
  if [[ " $* " == *" update "* ]]; then
    if [[ -s "$REPOSITORIES/docker.list" ]]; then
      grep -Fq "URIs: https://archive.ubuntu.com/ubuntu" "$REPOSITORIES/ubuntu.sources"
      grep -Fq 'Acquire::Languages "none";' "$REPOSITORIES/../apt.conf.d/99csk-bootstrap-indexes"
    fi
    for repo in docker kubernetes caddy-stable; do
      if [[ -s "$REPOSITORIES/$repo.list" ]]; then echo "$repo" >> "$EVENTS"; fi
    done
    echo update >> "$EVENTS"
    return "$APT_EXIT"
  fi
}
''' + step * (2 if installed == "yes" and status == 0 else 1)],
                    capture_output=True, text=True, timeout=10,
                    env={**os.environ, "INSTALLED": installed, "APT_EXIT": str(status),
                         "CALLS": str(root / "calls"), "EVENTS": str(root / "events"),
                         "REPOSITORIES": str(root / "apt/sources.list.d")},
                )
                self.assertEqual(result.returncode, status, result.stderr)
                self.assertEqual((root / "periodic/update-success-stamp").is_file(), status == 0)
                expected = ["docker", "kubernetes", "caddy-stable", "update"]
                if installed == "no":
                    expected = ["update"] + (expected if status == 0 else [])
                elif status == 0:
                    expected *= 2
                self.assertEqual((root / "events").read_text().splitlines(), expected)
                if status == 0:
                    for repository in (root / "apt/sources.list.d").glob("*.list"):
                        self.assertEqual(len(repository.read_text().splitlines()), 1)
                    self.assertIn("https://archive.ubuntu.com/ubuntu",
                                  (root / "apt/sources.list.d/ubuntu.sources").read_text())
                calls = (root / "calls").read_text().splitlines()
                installs = [call for call in calls if " install " in f" {call} "]
                self.assertEqual(installs, [
                    APT_ARGUMENTS + "-y install --no-install-recommends ca-certificates curl gpg",
                ] if installed == "no" and status == 0 else [])

    def test_other_bootstrap_tools_disable_recommended_packages(self):
        template = ROOT / "files/bastion-csk-installer-prereqs.sh.tftpl"
        with tempfile.TemporaryDirectory() as directory:
            versions = tool_versions().replace("var.bastion_image_name", hcl_string("ubuntu-noble-24.04-server-*"))
            script = console(
                f"templatefile({hcl_string(str(template))}, merge({versions}, {{ccf_dns_install_script = \"\"}}))",
                directory,
            )
            for label, packages in (
                ("Install Docker", "docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin"),
                ("8. Install kubectl", "kubectl"),
                ("14. Install Caddy", "caddy"),
            ):
                with self.subTest(tool=label):
                    command = script.split(f'log "=== {label} ==="\n', 1)[1].splitlines()[0]
                    result = subprocess.run(
                        ["bash", "-eu", "-c", apt_options(script) +
                         'apt-get(){ printf "%s\\n" "$*"; }\n' + command],
                        capture_output=True, text=True, timeout=10,
                    )
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stdout.strip(),
                                     APT_ARGUMENTS + "install -y --no-install-recommends " + packages)

    def test_ansible_collections_resolve_in_one_install(self):
        template = ROOT / "files/bastion-csk-installer-prereqs.sh.tftpl"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            versions = tool_versions().replace("var.bastion_image_name", hcl_string("ubuntu-resolute-26.04-server-*"))
            script = console(
                f"templatefile({hcl_string(str(template))}, merge({versions}, {{ccf_dns_install_script = \"\"}}))",
                directory,
            )
            step = script.split('log "=== 4. Install Ansible Collections ==="\n', 1)[1].split("# ===", 1)[0]
            (root / "bin").mkdir()
            galaxy = root / "bin/ansible-galaxy"
            galaxy.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$CALLS"\n')
            galaxy.chmod(0o755)
            result = subprocess.run(
                ["bash", "-eu", "-c", 'mkdir(){ :; }\n' + step],
                capture_output=True, text=True, timeout=10,
                env={**os.environ, "VENV_DIR": directory, "CALLS": str(root / "calls")},
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((root / "calls").read_text().splitlines(), [
                "collection install -p /usr/share/ansible/collections ansible.posix ansible.utils "
                "ansible.netcommon community.general kubernetes.core community.kubernetes",
            ])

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
                    runs = 2 if not (cloud_status or aws_status) else 1
                    result = subprocess.run(
                        ["/bin/sh"], input=script * runs, text=True, capture_output=True,
                        env={**os.environ, "PATH": f"{directory}:{os.environ['PATH']}", "CALLS": str(calls),
                             "CLOUD_INIT_EXIT": str(cloud_status), "AWS_EXIT": str(aws_status)},
                    )
                    self.assertEqual(result.returncode, cloud_status or aws_status)
                    self.assertEqual(calls.read_text().splitlines(),
                                     ["cloud-init"] if cloud_status else ["cloud-init", "aws"] * runs)


if __name__ == "__main__":
    unittest.main()

"""Offline checks for bastion bootstrap rendering, size, and readiness."""
import base64
import gzip
import hashlib
import http.server
import json
import os
import pwd
import re
import shutil
import signal
import subprocess
import tempfile
import textwrap
import threading
import unittest
from email.utils import formatdate
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "modules/bastion/main.tf").read_text()
APT_ARGUMENTS = ("-o Acquire::Retries=2 -o Acquire::http::Timeout=30 "
                 "-o Acquire::https::Timeout=30 -o DPkg::Lock::Timeout=300 ")


def apt_options(script):
    return re.search(r"^APT_OPTIONS=\(\n.*?^\)", script, re.M | re.S).group() + "\n"


def apt_source_configuration(script):
    return script.split("configure_ubuntu_apt_sources() {\n", 1)[1].split("\n}\n", 1)[0]


def apt_preparation(script, end="sudo install -m 0755"):
    return "configure_ubuntu_apt_sources() {\n" + script.split(
        "configure_ubuntu_apt_sources() {\n", 1)[1].split(end, 1)[0]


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
    versions = re.sub(r'(?<=")\s+(?=\w+\s*=)', ", ", versions).replace("\n", " ")
    return f"merge({versions}, {{apt_archive_mirrors = [], apt_security_mirrors = []}})"


class BastionBootstrapTests(unittest.TestCase):
    def test_mirror_inputs_reach_real_template_and_reject_unsafe_urls(self):
        names = ("bastion_apt_archive_mirrors", "bastion_apt_security_mirrors")
        root_variables = (ROOT / "variables.tf").read_text()
        module_variables = (ROOT / "modules/bastion/variables.tf").read_text()
        root_main = (ROOT / "main.tf").read_text()
        expression = re.search(r"bastion_user_data = (templatefile\(.*?\n  \))", SOURCE, re.S).group(1)
        expression = expression.replace("var.root_path", hcl_string(str(ROOT)))
        versions = tool_versions().replace("var.bastion_image_name", hcl_string("ubuntu-resolute-26.04-server-*"))
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            module = root / "bastion"
            module.mkdir()
            for path, source in ((root, root_variables), (module, module_variables)):
                (path / "variables.tf").write_text("\n".join(
                    re.search(rf'^variable "{name}" \{{\n.*?^\}}', source, re.M | re.S).group()
                    for name in names))
            arguments = "\n".join(re.search(rf"^ +{name} +=.*$", root_main, re.M).group()
                                  for name in names)
            (root / "main.tf").write_text(
                'module "bastion" {\nsource = "./bastion"\n' + arguments +
                '\n}\noutput "script" { value = module.bastion.script }\n')
            (module / "main.tf").write_text(
                f'locals {{\nbastion_tool_versions = {versions}\nccf_dns_install_script = ""\n'
                f'bastion_user_data = {expression}\n}}\noutput "script" {{ value = local.bastion_user_data }}\n')
            subprocess.run(["terraform", f"-chdir={root}", "init", "-backend=false", "-input=false"],
                           capture_output=True, text=True, check=True,
                           env={**os.environ, "CHECKPOINT_DISABLE": "1"})
            default_script = console("module.bastion.script", root)
            for name, kind, primary in (
                (names[0], "ARCHIVE", "https://archive.ubuntu.com/ubuntu"),
                (names[1], "SECURITY", "https://security.ubuntu.com/ubuntu"),
            ):
                expected = [primary, "https://azure.archive.ubuntu.com/ubuntu"]
                self.assertEqual(console(f"var.{name}", root), expected)
                self.assertEqual(console(f"var.{name}", module), expected)
                mirror_list = default_script.split(f"<<'APT_{kind}_MIRRORS'\n", 1)[1].split(
                    f"\nAPT_{kind}_MIRRORS", 1)[0]
                self.assertEqual(mirror_list.splitlines(),
                                 [f"{url}/\tpriority:{index}" for index, url in enumerate(expected, 1)])
            preparation = apt_preparation(default_script)
            self.assertLess(preparation.index("\nconfigure_ubuntu_apt_sources\n"),
                            preparation.index('log "=== Prepare APT repositories ==="'))
            self.assertEqual(preparation.count("\nconfigure_ubuntu_apt_sources\n"), 1)
            values = {name: ["https://primary.example/ubuntu", "https://backup.example/ubuntu/"]
                      for name in names}
            inputs = root / "terraform.tfvars.json"
            inputs.write_text(json.dumps(values))
            script = console("module.bastion.script", root)
            self.assertIn("https://primary.example/ubuntu/\tpriority:1\n", script)
            self.assertIn("https://backup.example/ubuntu/\tpriority:2\n", script)
            self.assertEqual(subprocess.run(["bash", "-n"], input=script, text=True,
                                           capture_output=True).returncode, 0)
            for name in names:
                for bad in ([""], ["file:/tmp/repo"], ["https://u:password@mirror.example/ubuntu"],
                            ["https://mirror.example/$(id)"], ["https://mirror.example/ubuntu\nid"],
                            ["https://same.example/ubuntu"] * 2):
                    with self.subTest(variable=name, bad=bad):
                        inputs.write_text(json.dumps({**values, name: bad}))
                        result = subprocess.run(
                            ["terraform", f"-chdir={root}", "plan", "-input=false", "-lock=false", "-no-color"],
                            capture_output=True, text=True, env={**os.environ, "CHECKPOINT_DISABLE": "1"})
                        self.assertNotEqual(result.returncode, 0, result.stdout)
                        self.assertIn(name, result.stderr)

    def test_ordered_archive_and_security_lists_apply_before_first_refresh(self):
        for archive, security in ((True, True), (True, False), (False, True)):
            with self.subTest(archive=archive, security=security), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                apt = root / "apt"
                (apt / "sources.list.d").mkdir(parents=True)
                (apt / "apt.conf.d").mkdir()
                archive_urls = ["https://archive-primary.example/ubuntu", "http://archive-backup.example/ubuntu/"] if archive else []
                security_urls = ["https://security-primary.example/ubuntu", "https://security-backup.example/ubuntu/"] if security else []
                versions = tool_versions().replace("var.bastion_image_name", hcl_string("ubuntu-resolute-26.04-server-*"))
                script = console(
                    f'templatefile({hcl_string(str(ROOT / "files/bastion-csk-installer-prereqs.sh.tftpl"))}, '
                    f'merge({versions}, {{ccf_dns_install_script = "", apt_archive_mirrors = '
                    f'{json.dumps(archive_urls)}, apt_security_mirrors = {json.dumps(security_urls)}}}))', root)
                step = apt_preparation(script).replace("/etc/apt", str(apt))
                fixtures = {
                    apt / "sources.list": (
                        "deb [signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] "
                        "http://ap-southeast-2.ec2.archive.ubuntu.com/ubuntu resolute main universe\n"
                        "deb https://security.ubuntu.com/ubuntu resolute-security main\n"),
                    apt / "sources.list.d/ubuntu.sources": (
                        "Types: deb deb-src\nURIs: https://archive.ubuntu.com/ubuntu\n"
                        "Suites: resolute resolute-updates resolute-backports\nComponents: main universe\n"
                        "Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg\n\n"
                        "Types: deb\nURIs: http://security.ubuntu.com/ubuntu/\n"
                        "Suites: resolute-security\nComponents: main universe\n"
                        "Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg\n"),
                    apt / "sources.list.d/custom.list": (
                        "deb https://download.docker.com/linux/ubuntu resolute stable\n"
                        "deb https://custom.example/ubuntu resolute main\n"
                        "deb http://security.ubuntu.com/ubuntu-custom resolute-security main\n"),
                }
                for path, contents in fixtures.items():
                    path.write_text(contents)
                expected_archive = (f"mirror+file:{apt}/mirrors/ubuntu-archive.list"
                                    if archive else "https://archive.ubuntu.com/ubuntu")
                expected_security = (f"mirror+file:{apt}/mirrors/ubuntu-security.list"
                                     if security else "https://security.ubuntu.com/ubuntu")
                expected = {
                    path: contents if path.name == "custom.list" else contents.replace(
                        "http://ap-southeast-2.ec2.archive.ubuntu.com/ubuntu", expected_archive).replace(
                        "https://archive.ubuntu.com/ubuntu", expected_archive).replace(
                        "http://security.ubuntu.com/ubuntu/", expected_security).replace(
                        "https://security.ubuntu.com/ubuntu", expected_security)
                    for path, contents in fixtures.items()
                }
                for path, contents in expected.items():
                    path.with_suffix(path.suffix + ".expected").write_text(contents)
                sed_shim = 'sed(){ command sed -E -i "" "${@:3}"; }\n' if os.uname().sysname == "Darwin" else ""
                result = subprocess.run(
                    ["bash", "-euo", "pipefail", "-c",
                     apt_options(script) + 'sudo(){ "$@"; }\nlog(){ :; }\ndpkg-query(){ :; }\n'
                     'apt-get(){ for source in "$APT/sources.list" "$APT/sources.list.d/"*; do '
                     '[[ "$source" != *.expected ]] || continue; cmp "$source" "$source.expected" || return; '
                     'done; printf "%s\\n" "$*" >> "$CALLS"; }\n' + sed_shim + step * 2],
                    capture_output=True, text=True, timeout=10,
                    env={**os.environ, "APT": str(apt), "CALLS": str(root / "calls")})
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual((root / "calls").read_text().splitlines(), [
                    APT_ARGUMENTS + "update -o APT::Update::Error-Mode=any",
                    APT_ARGUMENTS + "-y install --no-install-recommends ca-certificates curl gpg",
                ] * 2)
                for kind, urls in (("archive", archive_urls), ("security", security_urls)):
                    path = apt / f"mirrors/ubuntu-{kind}.list"
                    if urls:
                        self.assertEqual(path.read_text(), "".join(
                            f"{url.rstrip('/')}/\tpriority:{index}\n" for index, url in enumerate(urls, 1)))
                    else:
                        self.assertFalse(path.exists())
                for path, contents in expected.items():
                    self.assertEqual(path.read_text(), contents)

    @unittest.skipUnless(
        all(shutil.which(tool) for tool in ("apt-get", "dpkg", "dpkg-deb", "gpg", "gpg-connect-agent")),
        "Native APT/GPG integration requires a Linux host with these tools")
    def test_native_apt_metadata_and_package_failover(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            gnupg = root / "gnupg"
            gnupg.mkdir(mode=0o700)
            gpg = ["gpg", "--homedir", str(gnupg), "--batch", "--pinentry-mode", "loopback", "--passphrase", ""]
            try:
                subprocess.run(gpg + ["--quick-generate-key", "APT mirror fixture <apt@example.invalid>",
                                     "rsa2048", "sign", "1d"], capture_output=True, check=True)
                key = root / "fixture.gpg"
                key.write_bytes(subprocess.run(gpg + ["--export"], capture_output=True, check=True).stdout)
                architecture = subprocess.run(["dpkg", "--print-architecture"], capture_output=True,
                                              text=True, check=True).stdout.strip()
                repo = root / "repo"
                release_dir = repo / "dists/noble"
                packages = release_dir / f"main/binary-{architecture}/Packages"
                packages.parent.mkdir(parents=True)
                control = ("Package: apt-mirror-fixture\nVersion: 1.0\nArchitecture: all\n"
                           "Maintainer: Test <apt@example.invalid>\nDescription: Local fixture\n")
                package_dir = root / "package"
                (package_dir / "DEBIAN").mkdir(parents=True)
                (package_dir / "DEBIAN/control").write_text(control)
                package_path = "pool/main/a/apt-mirror-fixture/apt-mirror-fixture_1.0_all.deb"
                package_file = repo / package_path
                package_file.parent.mkdir(parents=True)
                subprocess.run(["dpkg-deb", "--root-owner-group", "--build", str(package_dir), str(package_file)],
                               capture_output=True, check=True)
                package_bytes = package_file.read_bytes()
                package_data = (control + f"Filename: {package_path}\nSize: {len(package_bytes)}\n"
                                f"SHA256: {hashlib.sha256(package_bytes).hexdigest()}\n\n").encode()
                packages.write_bytes(package_data)
                release = release_dir / "Release"
                release.write_text(
                    f"Origin: Local fixture\nLabel: Local fixture\nSuite: noble\nCodename: noble\n"
                    f"Date: {formatdate(usegmt=True)}\nArchitectures: {architecture}\nComponents: main\n"
                    f"SHA256:\n {hashlib.sha256(package_data).hexdigest()} {len(package_data)} "
                    f"main/binary-{architecture}/Packages\n")
                subprocess.run(gpg + ["--clearsign", "--output", str(release_dir / "InRelease"), str(release)],
                               capture_output=True, check=True)
                requests = []
                mode = "healthy"

                class MirrorHandler(http.server.SimpleHTTPRequestHandler):
                    def do_GET(self):
                        requests.append(self.path)
                        primary = self.path.startswith("/primary/")
                        package = self.path.endswith(".deb")
                        if (mode == "down" or (mode == "fallback" and primary) or
                                (mode == "package-fallback" and primary and package) or
                                (mode == "packages-down" and package)):
                            self.send_error(503)
                            return
                        self.path = "/" + self.path.split("/", 2)[2]
                        super().do_GET()

                    def __init__(self, *args, **kwargs):
                        super().__init__(*args, directory=str(repo), **kwargs)

                    def log_message(self, *_):
                        pass

                server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), MirrorHandler)
                worker = threading.Thread(target=server.serve_forever)
                worker.start()
                try:
                    port = server.server_address[1]
                    urls = [f"http://127.0.0.1:{port}/primary", f"http://127.0.0.1:{port}/backup"]
                    versions = tool_versions().replace("var.bastion_image_name", hcl_string("ubuntu-noble-24.04-server-*"))
                    script = console(
                        f'templatefile({hcl_string(str(ROOT / "files/bastion-csk-installer-prereqs.sh.tftpl"))}, '
                        f'merge({versions}, {{ccf_dns_install_script = "", apt_archive_mirrors = {json.dumps(urls)}}}))', root)
                    for mode in ("healthy", "fallback", "package-fallback", "packages-down", "down"):
                        with self.subTest(mode=mode):
                            requests.clear()
                            apt = root / mode
                            (apt / "sources.list.d").mkdir(parents=True)
                            (apt / "apt.conf.d").mkdir()
                            (apt / "lists/partial").mkdir(parents=True)
                            (apt / "cache/archives/partial").mkdir(parents=True)
                            (apt / "status").touch()
                            (apt / "sources.list").write_text(
                                f"deb [signed-by={key}] https://archive.ubuntu.com/ubuntu noble main\n")
                            config = apt / "isolated.conf"
                            config.write_text(f'Dir::Etc "{apt}";\n')
                            step = apt_source_configuration(script).replace("/etc/apt", str(apt))
                            subprocess.run(
                                ["bash", "-euo", "pipefail", "-c", 'sudo(){ "$@"; }\nlog(){ :; }\n' + step],
                                capture_output=True, text=True, check=True)
                            command = ["apt-get", "-o", f"Dir::Etc={apt}", "-o", f"Dir::State={apt}",
                                 "-o", f"Dir::Cache={apt / 'cache'}", "-o", f"Dir::Log={apt}",
                                 "-o", f"Dir::State::status={apt / 'status'}",
                                 "-o", f"APT::Sandbox::User={pwd.getpwuid(os.getuid()).pw_name}",
                                 "-o", "Acquire::http::Proxy=DIRECT", "-o", "Acquire::Retries=0",
                                 "-o", "Acquire::http::Timeout=2", "-o", "Acquire::Languages=none"]
                            result = subprocess.run(
                                command + ["update", "-o", "APT::Update::Error-Mode=any"],
                                capture_output=True, text=True, timeout=30,
                                env={**os.environ, "APT_CONFIG": str(config)})
                            if mode == "down":
                                self.assertNotEqual(result.returncode, 0)
                            else:
                                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                                self.assertTrue(any("Packages" in path.name for path in (apt / "lists").iterdir()))
                            self.assertTrue(any(path.startswith("/primary/") for path in requests), requests)
                            self.assertEqual(any(path.startswith("/backup/") for path in requests),
                                             mode in ("fallback", "down"), requests)
                            if mode != "down":
                                requests.clear()
                                downloads = apt / "downloads"
                                downloads.mkdir()
                                result = subprocess.run(
                                    command + ["download", "apt-mirror-fixture"], cwd=downloads,
                                    capture_output=True, text=True, timeout=30,
                                    env={**os.environ, "APT_CONFIG": str(config)})
                                self.assertEqual(result.returncode == 0, mode != "packages-down",
                                                 result.stdout + result.stderr)
                                if mode != "fallback":
                                    self.assertTrue(any(path.startswith("/primary/") and path.endswith(".deb")
                                                        for path in requests), requests)
                                self.assertEqual(any(path.startswith("/backup/") and path.endswith(".deb")
                                                     for path in requests), mode != "healthy", requests)
                                if mode != "packages-down":
                                    self.assertEqual(
                                        (downloads / package_file.name).read_bytes(), package_bytes)
                finally:
                    server.shutdown()
                    server.server_close()
                    worker.join()
            finally:
                agent = subprocess.run(
                    ["gpg-connect-agent", "--homedir", str(gnupg), "--no-autostart", "GETINFO pid", "/bye"],
                    capture_output=True, text=True)
                if agent.returncode == 0:
                    pid = int(re.search(r"^D ([0-9]+)$", agent.stdout, re.M).group(1))
                    os.kill(pid, signal.SIGTERM)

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
                step = apt_source_configuration(script).replace("/etc/apt", str(root / "apt"))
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
                    "deb http://archive.ubuntu.com/ubuntu resolute main\n"
                    "deb https://security.ubuntu.com/ubuntu/ resolute-security main\n"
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
            step = apt_source_configuration(script).replace("/etc/apt", str(root / "apt"))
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
                    "configure_ubuntu_apt_sources\n", 1)[0]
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
            scripts = {}
            for enabled in (False, True):
                archive = json.dumps(["https://archive.ubuntu.com/ubuntu",
                                      "https://azure.archive.ubuntu.com/ubuntu"] if enabled else [])
                security = json.dumps(["https://security.ubuntu.com/ubuntu",
                                       "https://azure.archive.ubuntu.com/ubuntu"] if enabled else [])
                scripts[enabled] = console(
                    f'templatefile({hcl_string(str(template))}, merge({versions}, '
                    f'{{ccf_dns_install_script = "", apt_archive_mirrors = {archive}, '
                    f'apt_security_mirrors = {security}}}))', rendering)
        self.assertNotIn("mirror+file:", scripts[False])
        cases = [(installed, status, enabled) for enabled in (False, True)
                 for installed, status in (("yes", 0), ("no", 0), ("yes", 100), ("no", 100))]
        for installed, status, enabled in cases:
            with self.subTest(installed=installed, status=status, enabled=enabled), tempfile.TemporaryDirectory() as directory:
                script = scripts[enabled]
                preparation = apt_preparation(script, 'log "=== Install Docker ==="')
                root = Path(directory)
                expected_archive = (f"mirror+file:{root}/apt/mirrors/ubuntu-archive.list"
                                    if enabled else "https://archive.ubuntu.com/ubuntu")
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
curl(){ if [[ "$*" == *stable.txt ]]; then echo v1.99.0; elif [[ "${3:-}" == -o ]]; then echo key > "$4"; else echo fixture-repository; fi; }
gpg(){
  if [[ -e "${@: -1}" && " $* " != *" --yes "* ]]; then return 1; fi
  echo key > "${@: -1}"
}
apt-get(){
  printf "%s\\n" "$*" >> "$CALLS"
  if [[ " $* " == *" update "* ]]; then
    if [[ -s "$REPOSITORIES/docker.list" ]]; then
      grep -Fq "URIs: $EXPECTED_ARCHIVE" "$REPOSITORIES/ubuntu.sources"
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
                         "REPOSITORIES": str(root / "apt/sources.list.d"),
                         "EXPECTED_ARCHIVE": expected_archive},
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
                    self.assertIn(expected_archive,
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

            galaxy.write_text("#!/bin/sh\nexit 1\n")
            pip = root / "bin/pip"
            pip.write_text('#!/bin/sh\nprintf "%s\\n" "$*" > "$CALLS"\n')
            pip.chmod(0o755)
            result = subprocess.run(
                ["bash", "-eu", "-c", 'mkdir(){ :; }; sleep(){ :; }; log(){ :; }\n' + step],
                capture_output=True, text=True, timeout=10,
                env={**os.environ, "VENV_DIR": directory, "CALLS": str(root / "calls"),
                     "ANSIBLE_CORE_VERSION": "9.9.9"},
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((root / "calls").read_text().splitlines(), ["install ansible ansible-core==9.9.9"])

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
            for user, home, enabled, mirrors in (
                ("ubuntu", "/home/ubuntu", False, False),
                ("ubuntu", "/home/ubuntu", True, False),
                ("root", "/root", True, False),
                ("ec2-user", "/home/ec2-user", True, False),
                ("ubuntu", "/home/ubuntu", True, True),
            ):
                with self.subTest(user=user, enabled=enabled, mirrors=mirrors):
                    install_dir = home + "/ccf-dns"
                    cmd_expr = commands.replace("local.ccf_dns_files", files).replace(
                        "local.ccf_dns_install_dir", hcl_string(install_dir)
                    ).replace("var.root_path", hcl_string(str(ROOT)))
                    install_commands = console(cmd_expr, directory)
                    install = block.replace("${local.ccf_dns_install_user}", user).replace(
                        "${local.ccf_dns_install_dir}", install_dir
                    ).replace("${local.ccf_dns_file_install_commands}", install_commands).replace("$${", "${")
                    archive_urls = json.dumps([
                        "https://archive.ubuntu.com/ubuntu", "https://azure.archive.ubuntu.com/ubuntu",
                    ] if mirrors else [])
                    security_urls = json.dumps([
                        "https://security.ubuntu.com/ubuntu", "https://azure.archive.ubuntu.com/ubuntu",
                    ] if mirrors else [])
                    expression = (
                        f"templatefile({hcl_string(str(template))}, merge({versions}, "
                        f"{{ccf_dns_install_script = {hcl_string(install if enabled else '')}, "
                        f"apt_archive_mirrors = {archive_urls}, apt_security_mirrors = {security_urls}}}))"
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

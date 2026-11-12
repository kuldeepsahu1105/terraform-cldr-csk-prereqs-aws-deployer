"""Offline compatibility tests for the CCF DNS record sync scripts."""
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts" / "ccf-dns"


class CcfDnsBashCompatibilityTests(unittest.TestCase):
    def test_scripts_use_bash_32_compatible_lowercasing(self):
        for name in ("sync-private-records.sh", "sync-public-records.sh"):
            with self.subTest(script=name):
                source = (SCRIPTS / name).read_text()
                self.assertIsNone(re.search(r"\$\{[^}\n]*,,", source))

    def test_record_writes_need_no_confirmation_and_dry_run_never_writes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            aws = root / "aws"
            aws.write_text(
                "#!/bin/bash\n"
                "case \"$*\" in\n"
                "  *HostedZone.Name*) printf 'example.com.\\n' ;;\n"
                "  *HostedZone.Config.PrivateZone*) printf '%s\\n' \"$MOCK_PRIVATE\" ;;\n"
                "  *list-resource-record-sets*)\n"
                "    if [ \"$MOCK_RECORD_COUNT\" = 0 ]; then printf '[]\\n';\n"
                "    else printf '[{\"Type\":\"A\",\"TTL\":60,\"ResourceRecords\":[{\"Value\":\"192.0.2.99\"}]}]\\n'; fi ;;\n"
                "  *change-resource-record-sets*)\n"
                "    while [ \"$1\" != --change-batch ]; do shift; done\n"
                "    printf '%s\\n' \"$2\" >> \"$MOCK_LOG\" ;;\n"
                "  *) printf 'Unexpected AWS call: %s\\n' \"$*\" >&2; exit 1 ;;\n"
                "esac\n"
            )
            aws.chmod(0o755)
            log = root / "aws.log"
            env = {**os.environ, "PATH": f"{root}{os.pathsep}{os.environ['PATH']}",
                   "MOCK_LOG": str(log)}
            for name, options, private in (
                ("sync-private-records.sh", ["--region", "us-east-1",
                    "--nlb-dns", "internal.example.com", "--private-zone-id", "Z123",
                    "--nlb-hosted-zone-id", "Z456"], "true"),
                ("sync-public-records.sh", ["route53", "--bastion-ip", "192.0.2.10",
                    "--hosted-zone-id", "Z123"], "false"),
            ):
                for count, action in (("0", "CREATE"), ("1", "UPSERT")):
                    for flags in ([], ["--yes"], ["--dry-run"], ["--dry-run", "--yes"]):
                        with self.subTest(script=name, action=action, flags=flags):
                            log.write_text("")
                            result = subprocess.run(
                                ["/bin/bash", str(SCRIPTS / name), *options,
                                 "--base-domain", "example.com", "--prefix", "ccf",
                                 "--record", "app", *flags],
                                env={**env, "MOCK_PRIVATE": private, "MOCK_RECORD_COUNT": count},
                                capture_output=True, text=True,
                            )
                            self.assertEqual(result.returncode, 0, result.stderr)
                            self.assertIn(f"[{action}] app.ccf.example.com", result.stdout)
                            if "--dry-run" in flags:
                                self.assertEqual(log.read_text(), "")
                            else:
                                changes = json.loads(log.read_text())["Changes"]
                                self.assertEqual(len(changes), 1)
                                self.assertEqual(changes[0]["Action"], action)
                                self.assertEqual(changes[0]["ResourceRecordSet"]["Name"],
                                                 "app.ccf.example.com.")

    def test_zone_creation_requires_confirmation(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            aws = root / "aws"
            aws.write_text(
                "#!/bin/bash\n"
                "case \"$*\" in\n"
                "  *list-hosted-zones-by-name*example.com.*) "
                "case \"$*\" in *child.example.com.*) : ;; "
                "*) printf '/hostedzone/ZPARENT\\n' ;; esac ;;\n"
                "  *create-hosted-zone*) printf 'create\\n' >> \"$MOCK_LOG\"; "
                "printf '/hostedzone/ZNEW\\n' ;;\n"
                "  *DelegationSet.NameServers*) printf 'ns.example.com\\n' ;;\n"
                "  *change-resource-record-sets*) printf 'delegation\\n' >> \"$MOCK_LOG\" ;;\n"
                "  *) printf 'Unexpected AWS call: %s\\n' \"$*\" >&2; exit 1 ;;\n"
                "esac\n"
            )
            aws.chmod(0o755)
            log = root / "aws.log"
            env = {**os.environ, "PATH": f"{root}{os.pathsep}{os.environ['PATH']}",
                   "MOCK_LOG": str(log)}
            for flags in ([], ["--dry-run"], ["--yes"]):
                with self.subTest(flags=flags):
                    log.write_text("")
                    result = subprocess.run(
                        ["bash", str(SCRIPTS / "create-hosted-zones.sh"),
                         "--zone-name", "child.example.com", "--vpc-id", "vpc-123abc",
                         "--vpc-region", "us-east-1", *flags],
                        env=env, capture_output=True, text=True,
                    )
                    if not flags:
                        self.assertNotEqual(result.returncode, 0)
                        self.assertIn("rerun with --yes", result.stderr)
                        self.assertEqual(log.read_text(), "")
                    else:
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertEqual(log.read_text(),
                                         "create\ncreate\ndelegation\n" if flags == ["--yes"] else "")

    def test_mixed_case_names_and_explicit_zone_privacy(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            aws = root / "aws"
            aws.write_text(
                "#!/bin/bash\n"
                "case \"$*\" in\n"
                "  *HostedZone.Name*) printf 'EXAMPLE.COM.\\n' ;;\n"
                "  *HostedZone.Config.PrivateZone*) printf '%s\\n' \"$MOCK_PRIVATE\" ;;\n"
                "  *list-hosted-zones-by-name*) printf '/hostedzone/Z123\\n' ;;\n"
                "  *describe-load-balancers*) printf 'Z456\\n' ;;\n"
                "  *list-resource-record-sets*) printf '[]\\n' ;;\n"
                "  *) printf 'Unexpected AWS call: %s\\n' \"$*\" >&2; exit 1 ;;\n"
                "esac\n"
            )
            aws.chmod(0o755)
            jq = root / "jq"
            jq.write_text(
                "#!/bin/bash\n"
                "case \"$1\" in\n"
                "  length) printf '0\\n' ;;\n"
                "  -n) printf '{}\\n' ;;\n"
                "  -r) printf '\\n' ;;\n"
                "  *) exit 1 ;;\n"
                "esac\n"
            )
            jq.chmod(0o755)
            env = {**os.environ, "PATH": f"{root}{os.pathsep}{os.environ['PATH']}"}
            cases = (
                ("sync-private-records.sh", ["--region", "us-east-1",
                    "--nlb-dns", "INTERNAL.Example.COM.", "--private-zone-id", "Z123",
                    "--nlb-hosted-zone-id", "Z456"], "TrUe", "ALIAS internal.example.com"),
                ("sync-public-records.sh", ["all", "--bastion-ip", "192.0.2.10",
                    "--nlb-dns", "INTERNAL.Example.COM.", "--hosted-zone-id", "Z123"],
                    "FaLsE", "A 192.0.2.10"),
            )
            for name, options, private, target in cases:
                for names, expected in (
                    (["--prefix", "CcF", "--record", "app"], "app.ccf.example.com"),
                    (["--fqdn", "Console.AWC.Example.COM."], "console.awc.example.com"),
                ):
                    with self.subTest(script=name, names=names):
                        result = subprocess.run(
                            ["/bin/bash", str(SCRIPTS / name), *options,
                             "--base-domain", "EXAMPLE.COM.", *names, "--dry-run"],
                            env={**env, "MOCK_PRIVATE": private}, capture_output=True, text=True,
                        )
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertIn(f"[CREATE] {expected} -> {target}", result.stdout)
                with self.subTest(script=name, wrong_zone=True):
                    result = subprocess.run(
                        ["/bin/bash", str(SCRIPTS / name), *options,
                         "--base-domain", "EXAMPLE.COM.", "--prefix", "CcF", "--dry-run"],
                        env={**env, "MOCK_PRIVATE": "FaLsE" if private == "TrUe" else "TrUe"},
                        capture_output=True, text=True,
                    )
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("is not the", result.stderr)

            for name, options, target in (
                ("sync-private-records.sh", ["--region", "us-east-1",
                    "--nlb-dns", "INTERNAL.Example.COM."], "ALIAS internal.example.com"),
                ("sync-public-records.sh", ["route53", "--bastion-ip", "192.0.2.10"],
                    "A 192.0.2.10"),
            ):
                with self.subTest(script=name, discovery=True):
                    result = subprocess.run(
                        ["/bin/bash", str(SCRIPTS / name), *options, "--profile", "example",
                         "--base-domain", "EXAMPLE.COM.", "--prefix", "CcF", "--dry-run"],
                        env=env, capture_output=True, text=True,
                    )
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn(f"[CREATE] app.ccf.example.com -> {target}", result.stdout)
                    self.assertIn(f"[CREATE] storybook.ccf.example.com -> {target}", result.stdout)

            result = subprocess.run(
                ["/bin/bash", str(SCRIPTS / "sync-public-records.sh"), "caddy",
                 "--base-domain", "EXAMPLE.COM.", "--fqdn", "Console.AWC.Example.COM.",
                 "--nlb-dns", "INTERNAL.Example.COM.", "--out-dir", directory],
                env=env, capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            caddyfile = (root / "ccf.caddyfile").read_text()
            self.assertIn("console.awc.example.com {", caddyfile)
            self.assertIn("reverse_proxy https://internal.example.com:443", caddyfile)


if __name__ == "__main__":
    unittest.main()

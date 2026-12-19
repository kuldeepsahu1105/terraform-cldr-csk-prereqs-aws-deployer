#!/usr/bin/env python3
"""Render IAM policies and bastion user data from the repository, without apply."""

import argparse
import base64
import gzip
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]


def resources(module):
    yield from module.get("resources", [])
    for child in module.get("child_modules", []):
        yield from resources(child)


def export(plan, directory):
    files = {}
    policies = []
    inline = []
    instance = None
    boundary = None
    for resource in resources(plan["planned_values"]["root_module"]):
        values = resource["values"]
        kind = resource["type"]
        if kind == "aws_iam_policy":
            name = values["name"]
            document = values.get("policy")
            if not document:
                raise ValueError(f"{name}: policy is unknown; supply real dependency IDs")
            files[name + ".json"] = json.dumps(json.loads(document), indent=2) + "\n"
            if name.endswith("-workload-boundary"):
                boundary = name
            else:
                policies.append(name)
        elif kind == "aws_iam_role_policy":
            name = values["name"]
            files[name + ".json"] = json.dumps(json.loads(values["policy"]), indent=2) + "\n"
            inline.append(name)
        elif kind == "aws_iam_role":
            files["bastion-trust.json"] = json.dumps(
                json.loads(values["assume_role_policy"]), indent=2
            ) + "\n"
        elif kind == "aws_instance":
            instance = values
    if len(policies) != 5 or instance is None or boundary is None:
        raise ValueError("Expected five workload IAM policies, a protected boundary and one bastion")
    if not any("elasticloadbalancing:DescribeLoadBalancers" in text for text in files.values()):
        raise ValueError("Checkout lacks the bastion ELB discovery grant; use current main")
    if not any("ec2:DescribeInstances" in text for name, text in files.items()
               if name in {name + ".json" for name in inline}):
        raise ValueError("Checkout lacks the bastion EC2 discovery grant; use current main")
    encoded = instance.get("user_data_base64")
    if not encoded:
        raise ValueError("Bastion bootstrap is unknown in plan")
    compressed = base64.b64decode(encoded, validate=True)
    if len(compressed) > 16384:
        raise ValueError("Bastion user data exceeds EC2's 16 KiB limit")
    files["bastion-user-data.gz"] = compressed
    files["bastion-user-data.base64.txt"] = encoded + "\n"
    files["bastion-user-data.sh"] = gzip.decompress(compressed).decode()
    files["manifest.json"] = json.dumps({
        "workload_policies": sorted(policies), "bastion_inline_policies": sorted(inline),
        "workload_boundary_policy": boundary,
        "ami": instance["ami"], "instance_type": instance["instance_type"],
        "root_block_device": instance["root_block_device"],
        "disable_api_termination": instance.get("disable_api_termination", False),
        "metadata_options": instance.get("metadata_options", []),
    }, indent=2) + "\n"
    for name in files:
        if Path(name).name != name or not re.fullmatch(r"[A-Za-z0-9._-]+", name):
            raise ValueError("Unsafe artifact name: " + name)
        if (directory / name).exists():
            raise ValueError("Refusing to overwrite: " + str(directory / name))
    for name, content in files.items():
        with (directory / name).open("xb") as stream:
            os.chmod(directory / name, 0o600)
            stream.write(content if isinstance(content, bytes) else content.encode())
    return len(files)


def configuration(config):
    required = ("prefix", "region", "vpc_id", "public_subnet_id", "intra_sg_id",
                "s3_bucket_arn", "public_zone_id", "private_zone_id", "efs_arn")
    for key in required:
        if not config.get(key) or "REPLACE" in config[key]:
            raise ValueError("Supply a real value for " + key)
    prefix, region = config["prefix"], config["region"]
    if not re.fullmatch(r"[a-z][a-z0-9]{3,9}", prefix):
        raise ValueError("prefix must be 4-10 lowercase letters/digits starting with a letter")
    partition = config.get("partition", "aws")
    tags = config.get("tags", {"Owner": "manual-operator"})
    zone_arns = [f"arn:{partition}:route53:::hostedzone/{config[key]}"
                 for key in ("public_zone_id", "private_zone_id")]
    identity = {
        "source": str(ROOT / "modules/identity"),
        "prefix": prefix, "aws_region": region, "common_tags": tags,
        "root_path": str(ROOT), "vpc_id": config["vpc_id"],
        "s3_bucket_arn": config["s3_bucket_arn"],
        "route53_public_zone_arn": zone_arns[0], "route53_private_zone_arn": zone_arns[1],
        "create_iam_user": False, "create_iam_policies": True,
        "iam_additional_name_patterns": [],
    }
    if 'variable "efs_file_system_arn"' in (ROOT / "modules/identity/variables.tf").read_text():
        identity["efs_file_system_arn"] = config["efs_arn"]
    bastion = {
        "source": str(ROOT / "modules/bastion"),
        "prefix": prefix, "aws_region": region, "common_tags": tags,
        "root_path": str(ROOT), "vpc_id": config["vpc_id"],
        "public_subnet_id": config["public_subnet_id"],
        "intra_cluster_security_group_id": config["intra_sg_id"],
        "route53_hosted_zone_arns": zone_arns, "create_bastion": True,
        "bastion_instance_type": config.get("instance_type", "t3.medium"),
        "bastion_use_eip": True,
        "bastion_image_name": config.get(
            "image_name", "ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"),
        "bastion_image_owner": "099720109477",
        "bastion_ssh_allowed_cidrs": [], "bastion_include_current_ip": False,
        "bastion_operator_public_ip": "", "bastion_enable_ssm": True,
        "bastion_ssm_only": True, "bastion_require_imdsv2": True,
        "bastion_imds_hop_limit": 1, "install_ccf_dns_scripts": True,
        "ccf_dns_install_user": "ubuntu",
    }
    return {
        "terraform": {"required_providers": {
            name: {"source": "hashicorp/" + name}
            for name in ("aws", "tls", "local", "null", "external")
        }},
        "provider": {"aws": {"region": region}},
        "module": {"identity": identity, "bastion": bastion},
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path, required=True,
                        help="JSON with prefix, region and dependency IDs; see manual runbook")
    parser.add_argument("--out-dir", type=Path, required=True)
    args = parser.parse_args()
    config = configuration(json.loads(args.config.read_text()))
    args.out_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="render-manual-") as work:
        work = Path(work)
        (work / "main.tf.json").write_text(json.dumps(config))
        (work / ".terraform.lock.hcl").write_bytes((ROOT / ".terraform.lock.hcl").read_bytes())
        env = {**os.environ, "TF_WORKSPACE": "default", "TF_INPUT": "0"}
        # Do not let a caller's workspace/data directory redirect this scratch plan.
        for key in ("TF_DATA_DIR", "TF_CLI_ARGS", "TF_CLI_ARGS_init",
                    "TF_CLI_ARGS_plan", "TF_CLI_ARGS_show"):
            env.pop(key, None)
        for command in [
            ["init", "-backend=false", "-lockfile=readonly", "-no-color"],
            ["plan", "-refresh=false", "-input=false", "-lock=false",
             "-out=manual.plan", "-no-color"],
        ]:
            result = subprocess.run(["terraform", "-chdir=" + str(work), *command],
                                    text=True, capture_output=True, env=env)
            if result.returncode:
                raise RuntimeError(result.stdout + result.stderr)
        result = subprocess.run(
            ["terraform", "-chdir=" + str(work), "show", "-json", "manual.plan"],
            check=True, capture_output=True, text=True, env=env,
        )
        count = export(json.loads(result.stdout), args.out_dir)
    print(f"Rendered {count} files in {args.out_dir}. No apply or AWS writes performed.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, OSError, RuntimeError, subprocess.CalledProcessError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(1)

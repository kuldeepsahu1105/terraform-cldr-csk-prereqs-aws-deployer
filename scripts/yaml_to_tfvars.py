#!/usr/bin/env python3
"""Convert a YAML mapping to Terraform JSON variable values without providers."""

import argparse
import base64
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("yaml_file")
    parser.add_argument("output_file")
    parser.add_argument("prefix")
    args = parser.parse_args()

    source = Path(args.yaml_file).resolve(strict=True)
    terraform = os.environ.get("TF", "terraform")
    encoded_path = base64.b64encode(os.fsencode(source)).decode("ascii")
    expression = f'jsonencode(yamldecode(file(base64decode("{encoded_path}"))))\n'
    with tempfile.TemporaryDirectory(prefix="prereqs-yaml-console-") as directory:
        result = subprocess.run(
            [terraform, f"-chdir={directory}", "console", "-no-color"],
            input=expression, text=True, capture_output=True, check=False,
        )
    if result.returncode:
        raise ValueError("Could not decode YAML with Terraform; check the input file's syntax and supported YAML types.")
    values = json.loads(json.loads(result.stdout))
    if not isinstance(values, dict):
        raise ValueError("YAML input must be a mapping of Terraform variable names to values.")
    if not all(isinstance(key, str) for key in values):
        raise ValueError("YAML input variable names must be strings.")
    if values.get("prefix") != args.prefix:
        raise ValueError("YAML prefix must exactly match the explicitly supplied PREFIX.")
    root = Path(__file__).resolve().parent.parent
    names = {
        name
        for path in root.glob("*.tf")
        for name in re.findall(r'(?m)^variable\s+"([^"]+)"\s*\{', path.read_text(encoding="utf-8"))
    }
    unknown = sorted(set(values) - names)
    if unknown:
        raise ValueError(f"Unknown Terraform input names: {', '.join(unknown)}")
    output = Path(args.output_file)
    fd = os.open(output, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        json.dump(values, handle)
        handle.write("\n")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(1)

#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

modules=(network identity storage dns bastion efs)

for module in "${modules[@]}"; do
  test -f "modules/${module}/main.tf" || {
    printf 'missing module entrypoint: modules/%s/main.tf\n' "$module" >&2
    exit 1
  }
  grep -q "module \"${module}\"" main.tf || {
    printf 'root module does not compose module.%s\n' "$module" >&2
    exit 1
  }
done

if grep -R -E '^resource "(aws_|tls_|null_|local_sensitive_file)' --include='*.tf' . \
  --exclude-dir=.terraform --exclude-dir=modules; then
  printf 'infrastructure resources must live under modules/\n' >&2
  exit 1
fi

grep -q 'root_path[[:space:]]*=[[:space:]]*path.root' main.tf
grep -q 'module.network.aws_vpc.csk' moved.tf
grep -q 'module.identity.local_file.credentials_csv' moved.tf
grep -q 'module.bastion.local_sensitive_file.bastion_pem_file' moved.tf

s3_multipart_list_count="$(
  awk '
    /sid = "AllowBucketList"/ { in_bucket_list = 1 }
    /sid = "AllowObjectReadWrite"/ { in_bucket_list = 0 }
    in_bucket_list && /"s3:ListBucketMultipartUploads"/ { count++ }
    END { print count + 0 }
  ' modules/identity/main.tf
)"
test "$s3_multipart_list_count" -eq 1 || {
  printf 'AllowBucketList must include s3:ListBucketMultipartUploads exactly once\n' >&2
  exit 1
}

printf 'module architecture contract passed\n'

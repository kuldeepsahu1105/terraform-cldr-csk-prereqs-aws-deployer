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
grep -q 'bastion_user_data_base64[[:space:]]*=[[:space:]]*base64gzip' modules/bastion/main.tf
grep -q 'length(local.bastion_user_data_base64)[[:space:]]*<[[:space:]]*21848' modules/bastion/main.tf
grep -q 'bastion_name[[:space:]]*=[[:space:]]*"${var.prefix}-bastion"' modules/bastion/main.tf
grep -q 'Name[[:space:]]*=[[:space:]]*local\.bastion_name' modules/bastion/main.tf

for toolkit_file in \
  create-hosted-zones.sh \
  external-dns-values.example.yaml \
  sync-awc-core.sh \
  sync-awc-data-services.sh \
  sync-private-records.sh \
  sync-public-records.sh \
  lib/caddy-reload.sh; do
  grep -q "\"${toolkit_file}\"" modules/bastion/main.tf || {
    printf 'bastion toolkit payload missing scripts/ccf-dns/%s\n' "$toolkit_file" >&2
    exit 1
  }
done

read -r bucket_action_total bucket_action_in_bucket object_action_total object_action_in_object \
  bucket_resource_in_bucket object_resource_in_bucket bucket_resource_in_object object_resource_in_object < <(
  awk '
    /sid = "AllowBucketList"/ { statement = "bucket" }
    /sid = "AllowObjectReadWrite"/ { statement = "object" }

    /"s3:ListBucketMultipartUploads"/ && statement == "bucket" {
      bucket_action_total++
      if (statement == "bucket") bucket_action_in_bucket++
    }

    /"s3:\*"/ {
      object_action_total++
      if (statement == "object") object_action_in_object++
    }

    /^[[:space:]]*var\.s3_bucket_arn[[:space:]]*$/ {
      if (statement == "bucket") bucket_resource_in_bucket++
      if (statement == "object") bucket_resource_in_object++
    }

    /"\$\{var\.s3_bucket_arn\}\/\*"/ {
      if (statement == "bucket") object_resource_in_bucket++
      if (statement == "object") object_resource_in_object++
    }

    END {
      print bucket_action_total + 0,
        bucket_action_in_bucket + 0,
        object_action_total + 0,
        object_action_in_object + 0,
        bucket_resource_in_bucket + 0,
        object_resource_in_bucket + 0,
        bucket_resource_in_object + 0,
        object_resource_in_object + 0
    }
  ' modules/identity/main.tf
)

test "$bucket_action_total" -eq 1 && test "$bucket_action_in_bucket" -eq 1 || {
  printf 's3:ListBucketMultipartUploads must appear exactly once in AllowBucketList\n' >&2
  exit 1
}

test "$object_action_total" -eq 1 && test "$object_action_in_object" -eq 1 || {
  printf 'Full S3 object permissions must appear exactly once in AllowObjectReadWrite\n' >&2
  exit 1
}

test "$bucket_resource_in_bucket" -eq 1 && test "$object_resource_in_bucket" -eq 0 || {
  printf 'AllowBucketList must be scoped only to var.s3_bucket_arn\n' >&2
  exit 1
}

test "$bucket_resource_in_object" -eq 0 && test "$object_resource_in_object" -eq 1 || {
  printf 'AllowObjectReadWrite must be scoped only to ${var.s3_bucket_arn}/*\n' >&2
  exit 1
}

grep -q 'Action[[:space:]]*=[[:space:]]*\["route53:GetHostedZone"' modules/bastion/main.tf || {
  printf 'The bastion Route 53 policy must grant GetHostedZone\n' >&2
  exit 1
}
grep -q 'Resource[[:space:]]*=[[:space:]]*var.route53_hosted_zone_arns' modules/bastion/main.tf || {
  printf 'The bastion GetHostedZone permission must be scoped to configured hosted zones\n' >&2
  exit 1
}

printf 'module architecture contract passed\n'
python3 -B "$repo_root/tests/test_bastion_bootstrap.py"

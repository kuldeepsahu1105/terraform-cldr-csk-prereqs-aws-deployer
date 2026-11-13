provider "aws" {
  region                      = "us-east-1"
  access_key                  = "testing"
  secret_key                  = "testing"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

mock_provider "local" {}

run "s3_listing_is_unrestricted_but_other_actions_remain_scoped" {
  command = plan

  module {
    source = "./modules/identity"
  }

  variables {
    prefix                       = "test"
    aws_region                   = "us-east-1"
    common_tags                  = {}
    root_path                    = "."
    vpc_id                       = "vpc-test"
    s3_bucket_arn                = "arn:aws:s3:::stack-bucket"
    route53_public_zone_arn      = "arn:aws:route53:::hostedzone/ZPUBLIC"
    route53_private_zone_arn     = "arn:aws:route53:::hostedzone/ZPRIVATE"
    create_iam_user              = false
    create_iam_policies          = true
    iam_additional_name_patterns = []
  }

  assert {
    condition = anytrue([
      for statement in jsondecode(data.aws_iam_policy_document.ccf_restricted_s3[0].json).Statement :
      try(toset(statement.Action), toset([statement.Action])) == toset(["s3:ListBucket"]) &&
      try(toset(statement.Resource), toset([statement.Resource])) == toset(["arn:aws:s3:::*"])
    ])
    error_message = "ListBucket must be allowed on all S3 bucket ARNs."
  }

  assert {
    condition = alltrue([
      for statement in jsondecode(data.aws_iam_policy_document.ccf_restricted_s3[0].json).Statement :
      !contains(try(tolist(statement.Resource), [statement.Resource]), "arn:aws:s3:::*") ||
      try(toset(statement.Action), toset([statement.Action])) == toset(["s3:ListBucket"])
    ])
    error_message = "No other S3 actions may be granted on all buckets."
  }

  assert {
    condition = alltrue([
      for statement in jsondecode(data.aws_iam_policy_document.ccf_restricted_s3[0].json).Statement :
      contains(try(tolist(statement.Resource), [statement.Resource]), "arn:aws:s3:::*") ||
      alltrue([
        for resource in try(tolist(statement.Resource), [statement.Resource]) :
        contains(["arn:aws:s3:::stack-bucket", "arn:aws:s3:::stack-bucket/*"], resource)
      ])
    ])
    error_message = "All other S3 permissions must remain scoped to the stack bucket."
  }
}

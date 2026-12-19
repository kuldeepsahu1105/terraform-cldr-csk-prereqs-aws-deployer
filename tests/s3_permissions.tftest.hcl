provider "aws" {
  region                      = "us-east-1"
  access_key                  = "testing"
  secret_key                  = "testing"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

mock_provider "local" {}

override_data {
  target = data.aws_caller_identity.current
  values = { account_id = "123456789012" }
}

run "bucket_reads_are_unrestricted_but_objects_are_stack_scoped" {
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
      try(toset(statement.Action), toset([statement.Action])) == toset(["s3:ListAllMyBuckets", "s3:GetAccountPublicAccessBlock"]) &&
      try(toset(statement.Resource), toset([statement.Resource])) == toset(["*"])
    ])
    error_message = "Bucket discovery must be allowed at the account level."
  }

  assert {
    condition = anytrue([
      for statement in jsondecode(data.aws_iam_policy_document.ccf_restricted_s3[0].json).Statement :
      try(toset(statement.Resource), toset([statement.Resource])) == toset(["arn:aws:s3:::*"]) &&
      contains(try(tolist(statement.Action), [statement.Action]), "s3:ListBucket") &&
      contains(try(tolist(statement.Action), [statement.Action]), "s3:GetBucketLocation") &&
      alltrue([
        for action in try(tolist(statement.Action), [statement.Action]) :
        !strcontains(action, "*") &&
        can(regex("^s3:(GetBucket|GetAccelerateConfiguration$|GetAnalyticsConfiguration$|GetEncryptionConfiguration$|GetIntelligentTieringConfiguration$|GetInventoryConfiguration$|GetLifecycleConfiguration$|GetMetricsConfiguration$|GetReplicationConfiguration$|ListBucket|ListTagsForResource$)", action))
      ])
    ])
    error_message = "All-bucket permissions must contain only explicit bucket-level read actions."
  }

  assert {
    condition = alltrue([
      for statement in jsondecode(data.aws_iam_policy_document.ccf_restricted_s3[0].json).Statement :
      contains(try(tolist(statement.Resource), [statement.Resource]), "arn:aws:s3:::stack-bucket/*") ||
      !contains(try(tolist(statement.Action), [statement.Action]), "s3:*")
      ]) && anytrue([
      for statement in jsondecode(data.aws_iam_policy_document.ccf_restricted_s3[0].json).Statement :
      try(toset(statement.Resource), toset([statement.Resource])) == toset(["arn:aws:s3:::stack-bucket/*"]) &&
      contains(try(tolist(statement.Action), [statement.Action]), "s3:*")
    ])
    error_message = "Full object permissions must be limited to the stack bucket's objects."
  }

  assert {
    condition = alltrue([
      for statement in jsondecode(data.aws_iam_policy_document.ccf_restricted_s3[0].json).Statement :
      try(toset(statement.Resource), toset([statement.Resource])) == toset(["*"]) ?
      try(toset(statement.Action), toset([statement.Action])) == toset(["s3:ListAllMyBuckets", "s3:GetAccountPublicAccessBlock"]) :
      try(toset(statement.Resource), toset([statement.Resource])) == toset(["arn:aws:s3:::*"]) ?
      alltrue([
        for action in try(tolist(statement.Action), [statement.Action]) :
        !strcontains(action, "*") &&
        can(regex("^s3:(GetBucket|GetAccelerateConfiguration$|GetAnalyticsConfiguration$|GetEncryptionConfiguration$|GetIntelligentTieringConfiguration$|GetInventoryConfiguration$|GetLifecycleConfiguration$|GetMetricsConfiguration$|GetReplicationConfiguration$|ListBucket|ListTagsForResource$)", action))
      ]) :
      alltrue([
        for resource in try(tolist(statement.Resource), [statement.Resource]) :
        contains(["arn:aws:s3:::stack-bucket", "arn:aws:s3:::stack-bucket/*"], resource)
      ])
    ])
    error_message = "Broad resources may grant only bucket discovery and explicit bucket-level reads."
  }
}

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
override_data {
  target = data.aws_iam_role.approved
  values = {
    arn                  = "arn:aws:iam::123456789012:role/test-workload"
    permissions_boundary = "arn:aws:iam::123456789012:policy/ccf-restricted-test-workload-boundary"
  }
}
run "protected_boundary_and_approved_role_management" {
  command = plan
  module { source = "./modules/identity" }
  variables {
    prefix                       = "test"
    aws_region                   = "us-east-1"
    common_tags                  = {}
    root_path                    = "."
    vpc_id                       = "vpc-test"
    s3_bucket_arn                = "arn:aws:s3:::test-bucket"
    route53_public_zone_arn      = "arn:aws:route53:::hostedzone/ZPUBLIC"
    route53_private_zone_arn     = "arn:aws:route53:::hostedzone/ZPRIVATE"
    create_iam_user              = false
    create_iam_policies          = true
    iam_additional_name_patterns = []
    iam_approved_role_arns       = ["arn:aws:iam::123456789012:role/test-workload"]
  }
  assert {
    condition = alltrue([
      for s in jsondecode(data.aws_iam_policy_document.ccf_restricted_iam[0].json).Statement :
      !contains(try(tolist(s.Action), [s.Action]), "iam:PassRole") ||
      try(toset(s.Resource), toset([s.Resource])) == toset(var.iam_approved_role_arns)
    ])
    error_message = "PassRole must target only exact approved roles."
  }
  assert {
    condition = anytrue([
      for s in jsondecode(data.aws_iam_policy_document.ccf_restricted_iam[0].json).Statement :
      try(s.Sid, "") == "CreateBoundaryProtectedRoles" &&
      try(s.Condition.ArnEquals["iam:PermissionsBoundary"], "") == local.iam_boundary_arn
    ])
    error_message = "CreateRole must require the protected boundary."
  }
  assert {
    condition = anytrue([
      for s in jsondecode(data.aws_iam_policy_document.ccf_restricted_iam[0].json).Statement :
      try(s.Sid, "") == "ProtectRoleBoundaries" && s.Effect == "Deny"
      ]) && anytrue([
      for s in jsondecode(data.aws_iam_policy_document.ccf_restricted_iam[0].json).Statement :
      try(s.Sid, "") == "ProtectProvisionerManagedPolicies" && s.Effect == "Deny" &&
      contains(try(tolist(s.Resource), [s.Resource]), local.iam_boundary_arn)
    ])
    error_message = "Workload users must not alter boundaries or provisioner policies."
  }
  assert {
    condition = alltrue([
      for s in jsondecode(data.aws_iam_policy_document.workload_boundary[0].json).Statement :
      alltrue([
        for a in try(tolist(s.Action), [s.Action]) :
        !startswith(a, "iam:") || contains(["iam:Get*", "iam:List*"], a)
      ])
    ]) && length(data.aws_iam_policy_document.workload_boundary[0].minified_json) <= 6144
    error_message = "Boundary must fit AWS limits and must not allow IAM writes or privilege escalation."
  }
  assert {
    condition     = !contains(local.iam_attachable_policy_arns, "arn:aws:iam::aws:policy/*")
    error_message = "AWS managed policies must not be wildcard-attachable."
  }
  assert {
    condition = anytrue([
      for s in jsondecode(data.aws_iam_policy_document.workload_boundary[0].json).Statement :
      try(s.Sid, "") == "PreventRoleChaining" && s.Effect == "Deny" && contains(try(tolist(s.Action), [s.Action]), "sts:AssumeRole*")
    ])
    error_message = "Boundary must explicitly prevent role chaining, including resource-based trust grants."
  }
}
run "no_approved_roles_means_no_pass_or_edit" {
  command = plan
  module { source = "./modules/identity" }
  variables {
    prefix                       = "test"
    aws_region                   = "us-east-1"
    common_tags                  = {}
    root_path                    = "."
    vpc_id                       = "vpc-test"
    s3_bucket_arn                = "arn:aws:s3:::test-bucket"
    route53_public_zone_arn      = "arn:aws:route53:::hostedzone/ZPUBLIC"
    route53_private_zone_arn     = "arn:aws:route53:::hostedzone/ZPRIVATE"
    create_iam_user              = false
    create_iam_policies          = true
    iam_additional_name_patterns = []
    iam_approved_role_arns       = []
  }
  assert {
    condition = alltrue([
      for s in jsondecode(data.aws_iam_policy_document.ccf_restricted_iam[0].json).Statement :
      s.Effect != "Allow" || !anytrue([
        for a in try(tolist(s.Action), [s.Action]) :
        contains(["iam:PassRole", "iam:PutRolePolicy", "iam:DeleteRole", "iam:AttachRolePolicy"], a)
      ])
    ])
    error_message = "Empty role approval must fail closed for PassRole, role edits/deletes and attachment."
  }
}
run "reject_unbounded_approved_role" {
  command = plan
  module { source = "./modules/identity" }
  variables {
    prefix                       = "test"
    aws_region                   = "us-east-1"
    common_tags                  = {}
    root_path                    = "."
    vpc_id                       = "vpc-test"
    s3_bucket_arn                = "arn:aws:s3:::test-bucket"
    route53_public_zone_arn      = "arn:aws:route53:::hostedzone/ZPUBLIC"
    route53_private_zone_arn     = "arn:aws:route53:::hostedzone/ZPRIVATE"
    create_iam_user              = false
    create_iam_policies          = true
    iam_additional_name_patterns = []
    iam_approved_role_arns       = ["arn:aws:iam::123456789012:role/test-workload"]
  }
  override_data {
    target = data.aws_iam_role.approved
    values = {
      arn                  = "arn:aws:iam::123456789012:role/test-workload"
      permissions_boundary = ""
    }
  }
  expect_failures = [data.aws_iam_role.approved]
}

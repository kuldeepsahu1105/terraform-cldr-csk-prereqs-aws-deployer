run "disabled_by_default" {
  command = plan

  assert {
    condition     = length(null_resource.contract) == 0 && length(null_resource.external_transport) == 0
    error_message = "Disabled registration must create no resources."
  }
}

run "manual_handoff_enabled" {
  command = plan

  variables {
    enabled               = true
    ccf_url               = "https://ccf.example.test"
    ccf_domain            = "example-org"
    robot_access_key      = "robot-access"
    robot_secret_key      = "robot-secret"
    credential_name       = "aws-test"
    aws_account_id        = "123456789012"
    aws_region            = "us-east-1"
    aws_access_key_id     = "aws-access"
    aws_secret_access_key = "aws-secret"
  }

  assert {
    condition     = length(null_resource.contract) == 1 && length(null_resource.external_transport) == 0
    error_message = "Manual mode must validate one handoff contract without running HTTP transport."
  }
}

run "rejects_missing_enabled_inputs" {
  command = plan

  variables {
    enabled = true
  }

  expect_failures = [null_resource.contract]
}

run "external_transport_enabled" {
  command = plan

  variables {
    enabled                    = true
    ccf_url                    = "https://ccf.example.test"
    ccf_domain                 = "example-org"
    robot_access_key           = "robot-access"
    robot_secret_key           = "robot-secret"
    credential_name            = "aws-test"
    aws_account_id             = "123456789012"
    aws_region                 = "us-east-1"
    aws_access_key_id          = "aws-access"
    aws_secret_access_key      = "aws-secret"
    transport_mode    = "external"
    transport_command = "/opt/company/bin/register-hosted-ccf"
  }

  assert {
    condition     = length(null_resource.contract) == 1 && length(null_resource.external_transport) == 1
    error_message = "A complete external contract must plan the isolated transport resource."
  }
}

run "rejects_relative_external_command" {
  command = plan

  variables {
    enabled                 = true
    ccf_url                 = "https://ccf.example.test"
    ccf_domain              = "example-org"
    robot_access_key        = "robot-access"
    robot_secret_key        = "robot-secret"
    credential_name         = "aws-test"
    aws_account_id          = "123456789012"
    aws_region              = "us-east-1"
    aws_access_key_id       = "aws-access"
    aws_secret_access_key   = "aws-secret"
    transport_mode    = "external"
    transport_command = "register-hosted-ccf"
  }

  expect_failures = [null_resource.contract]
}

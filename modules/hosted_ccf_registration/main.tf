terraform {
  required_version = ">= 1.3"

  required_providers {
    null = {
      source  = "hashicorp/null"
      version = ">= 3.0"
    }
  }
}

resource "null_resource" "contract" {
  count = var.enabled ? 1 : 0

  triggers = {
    credential_name = var.credential_name
    aws_account_id  = var.aws_account_id
    aws_region      = var.aws_region
    transport_mode  = var.transport_mode
  }

  lifecycle {
    precondition {
      condition     = can(regex("^https://[^[:space:]]+$", var.ccf_url))
      error_message = "ccf_url must be a non-empty HTTPS URL when hosted CCF registration is enabled."
    }

    precondition {
      condition     = trimspace(var.ccf_domain) != ""
      error_message = "ccf_domain must be non-empty when hosted CCF registration is enabled."
    }

    precondition {
      condition     = trimspace(var.robot_access_key) != "" && trimspace(var.robot_secret_key) != ""
      error_message = "robot_access_key and robot_secret_key must be non-empty when hosted CCF registration is enabled."
    }

    precondition {
      condition     = trimspace(var.credential_name) != ""
      error_message = "credential_name must be non-empty when hosted CCF registration is enabled."
    }

    precondition {
      condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
      error_message = "aws_account_id must be a 12-digit AWS account ID when hosted CCF registration is enabled."
    }

    precondition {
      condition     = trimspace(var.aws_region) != ""
      error_message = "aws_region must be non-empty when hosted CCF registration is enabled."
    }

    precondition {
      condition     = trimspace(var.aws_access_key_id) != "" && trimspace(var.aws_secret_access_key) != ""
      error_message = "AWS credentials are required when hosted CCF registration is enabled. Supply explicit credentials or enable creation of the restricted IAM user."
    }

    precondition {
      condition     = contains(["manual", "external"], var.transport_mode)
      error_message = "transport_mode must be either \"manual\" or \"external\"."
    }

    precondition {
      condition     = var.transport_mode != "external" || can(regex("^/[^[:cntrl:]]+$", var.transport_command))
      error_message = "external transport requires transport_command to be an absolute executable path."
    }
  }
}

resource "null_resource" "external_transport" {
  count = var.enabled && var.transport_mode == "external" ? 1 : 0

  triggers = {
    contract_id       = null_resource.contract[0].id
    transport_command = var.transport_command
  }

  provisioner "local-exec" {
    command     = "${path.module}/scripts/invoke.sh"
    interpreter = ["/usr/bin/env", "bash", "-c"]

    environment = {
      CCF_TRANSPORT_COMMAND     = var.transport_command
      CCF_URL                   = var.ccf_url
      CCF_DOMAIN                = var.ccf_domain
      CCF_ROBOT_ACCESS_KEY      = var.robot_access_key
      CCF_ROBOT_SECRET_KEY      = var.robot_secret_key
      CCF_CREDENTIAL_NAME       = var.credential_name
      CCF_AWS_ACCOUNT_ID        = var.aws_account_id
      CCF_AWS_REGION            = var.aws_region
      CCF_AWS_ACCESS_KEY_ID     = var.aws_access_key_id
      CCF_AWS_SECRET_ACCESS_KEY = var.aws_secret_access_key
    }
  }

  depends_on = [null_resource.contract]
}

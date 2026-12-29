# Operator manual

Read it in the terminal with `make man`, or one topic with `make man TOPIC=<name>`.
Run commands from the repository root on your laptop.

## quickstart

NAME
    Create the AWS prerequisites for one stack.

SYNOPSIS
    make init-config PREFIX=<name>
    vi terraform.tfvars.<PREFIX>
    make show-config PREFIX=<name>
    make plan PREFIX=<name>
    make apply PREFIX=<name>

VERIFY IN THE FILE
    terraform.tfvars.<PREFIX>  prefix, aws_region, bastion_ssh_allowed_cidrs,
                               parent_hosted_zone, tags.Owner

## config

NAME
    Create and check stack configuration.

COMMANDS
    make init-config PREFIX=x     Copy the sample tfvars for a new stack
    make list-prefixes            List saved stacks
    make show-config PREFIX=x     Warns about template defaults

## apply

NAME
    Review and change AWS resources.

COMMANDS
    make plan PREFIX=x            Review changes; nothing is modified
    make apply PREFIX=x           Apply the reviewed plan
    make outputs PREFIX=x         Key Terraform outputs

EXPECTED OUTPUT
    Terraform ends with `Apply complete!` and writes <PREFIX>-csk-prereqs.json,
    the IAM credentials CSV and the bastion details.

## bastion

NAME
    Connect to the bastion after apply.

COMMANDS
    make ssh-bastion PREFIX=x     SSH with the Terraform PEM
    make ssm-bastion PREFIX=x     Session Manager
    make ice-bastion PREFIX=x     EC2 Instance Connect
    make show-bastion PREFIX=x    Print connect commands and key paths

## destroy

NAME
    Remove the prerequisites of one stack.

COMMANDS
    make destroy PREFIX=x

BEFORE YOU RUN IT
    Remove the clusters and products first (E2E repository: make destroy-all).
    A protected bastion needs the extra steps in docs/provisioning-runbook.md.
    For leftovers without Terraform state see docs/cleanup-prefix.md.

## errors

NAME
    Frequent failures and the next command.

    AccessDenied ... iam:CreateRole ... explicit deny in an identity-based policy
        The role was requested without the workload boundary
        (terraform output iam_workload_boundary_arn). Restricted users must
        always pass it. Run `make apply PREFIX=x` to update the IAM policy.

    ... with an explicit deny in a service control policy
        An AWS Organizations SCP blocks it; ask the organization administrator.

SEE ALSO
    README.md, docs/provisioning-runbook.md, docs/security-hardening.md

.PHONY: init fmt fmt-check validate plan apply destroy output-json ssh-bastion ssm-bastion docs

TF ?= terraform

init:
	$(TF) init

fmt:
	$(TF) fmt -recursive

fmt-check:
	$(TF) fmt -check -recursive

validate: init
	$(TF) validate

plan: init
	$(TF) plan

apply: init
	$(TF) apply

destroy: init
	$(TF) destroy

output-json:
	$(TF) output -json

ssh-bastion:
	@cmd=$$($(TF) output -raw bastion_ssh_login_command 2>/dev/null); \
	if [ -z "$$cmd" ]; then echo "SSH bastion access is not enabled (bastion_ssm_only may be true)."; exit 1; fi; \
	eval $$cmd

ssm-bastion:
	@cmd=$$($(TF) output -raw bastion_ssm_connect_command 2>/dev/null); \
	if [ -z "$$cmd" ]; then echo "SSM bastion access is not enabled."; exit 1; fi; \
	eval $$cmd

docs:
	terraform-docs markdown table --output-file docs/terraform-docs.md --output-mode inject .

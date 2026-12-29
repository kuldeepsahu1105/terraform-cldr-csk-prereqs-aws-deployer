# AWS CSK/CCF prereqs — operator Makefile
#
# Quick start:
#   make help
#   make init-config PREFIX=coetest   # creates terraform.tfvars.coetest + workspace coetest
#   vim terraform.tfvars.coetest
#   make show-config PREFIX=coetest
#   make apply PREFIX=coetest           # auto-selects workspace coetest

SHELL := /usr/bin/env bash

TF_ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
SCRIPTS := $(TF_ROOT)/scripts
TF      ?= terraform
PREFIX  ?=
export PREFIX
TF_AUTO_APPROVE ?= no
YAML_CONFIG ?=
PLAN_FILE ?=
export YAML_CONFIG PLAN_FILE
PYTHON ?= python3
INVENTORY ?=
PRICES ?=
COST_CONFIG ?=
BILLING ?=

ifneq ($(strip $(YAML_CONFIG)),)
ifneq ($(strip $(filter-out plan,$(if $(MAKECMDGOALS),$(MAKECMDGOALS),help))),)
$(error YAML_CONFIG is supported for make plan only; apply its saved plan without YAML_CONFIG)
endif
endif

.PHONY: help help-more init-config list-prefixes show-config show-bastion show-outputs \
	init validate fmt fmt-check dashboard-test test plan apply destroy workspace outputs output-json \
	ssh-bastion ice-bastion ssm-bastion docs cost-report test-cost-report

.DEFAULT_GOAL := help

help:
	@bash "$(SCRIPTS)/show-help.sh"

help-more:
	@bash "$(SCRIPTS)/show-help-more.sh"

.PHONY: man
man:
	@bash "$(SCRIPTS)/man.sh" "$(TOPIC)"

init-config:
	@bash "$(SCRIPTS)/init-config.sh" "$(if $(filter command line,$(origin PREFIX)),$(PREFIX),)"

list-prefixes:
	@bash "$(SCRIPTS)/list-prefixes.sh"

show-config:
	@bash "$(SCRIPTS)/show-config.sh"

show-bastion:
	@bash "$(SCRIPTS)/show-bastion.sh"

show-outputs:
	@bash "$(SCRIPTS)/show-outputs.sh"

init:
	@bash "$(SCRIPTS)/tf-wrap.sh" init

validate: init
	@$(TF) -chdir="$(TF_ROOT)" validate

fmt:
	@$(TF) -chdir="$(TF_ROOT)" fmt -recursive

fmt-check:
	@$(TF) -chdir="$(TF_ROOT)" fmt -check -recursive

dashboard-test:
	@$(PYTHON) "$(TF_ROOT)/dashboards/grafana/validate.py"

test:
	@$(MAKE) dashboard-test
	@$(PYTHON) -m unittest discover -s "$(TF_ROOT)/tests" -p 'test_e2e_checkout_paths.py' -v
	@$(PYTHON) -m unittest discover -s "$(TF_ROOT)/tests" -p 'test_bastion_bootstrap.py' -v
	@$(PYTHON) -m unittest discover -s "$(TF_ROOT)/tests" -p 'test_bastion_lifecycle.py' -v
	@$(PYTHON) -m unittest discover -s "$(TF_ROOT)/tests" -p 'test_yaml_input.py' -v
	@$(PYTHON) -m unittest discover -s "$(TF_ROOT)/tests" -p 'test_ccf_tagged_resources_policy.py' -v
	@$(PYTHON) -m unittest discover -s "$(TF_ROOT)/tests" -p 'test_ccf_dns_bash_compatibility.py' -v
	@bash "$(TF_ROOT)/tests/module-architecture.sh"
	@bash "$(TF_ROOT)/tests/ccf-dns-caddy-reload.sh"
	@bash "$(TF_ROOT)/tests/ccf-dns-awc.sh"
	@bash "$(TF_ROOT)/tests/ccf-dns-help.sh"
	@$(TF) -chdir="$(TF_ROOT)" test

workspace:
	@bash "$(SCRIPTS)/tf-wrap.sh" workspace

plan:
	@bash "$(SCRIPTS)/tf-wrap.sh" plan

apply:
	@bash "$(SCRIPTS)/tf-wrap.sh" apply

destroy:
	@bash "$(SCRIPTS)/tf-wrap.sh" destroy

outputs: show-outputs

output-json:
	@bash "$(SCRIPTS)/tf-wrap.sh" workspace >/dev/null
	@bash -c 'source "$(SCRIPTS)/lib/common.sh"; prepare_terraform; $(TF) -chdir="$(TF_ROOT)" output -json'

ssh-bastion:
	@bash "$(SCRIPTS)/bastion-connect.sh" ssh

ice-bastion:
	@bash "$(SCRIPTS)/bastion-connect.sh" ice

ssm-bastion:
	@bash "$(SCRIPTS)/bastion-connect.sh" ssm

docs:
	terraform-docs markdown table --output-file docs/terraform-docs.md --output-mode inject .

# Deliberately independent of tf-wrap: consumes only saved exports, no cloud calls.
cost-report:
	@test -n "$(PREFIX)" && test -n "$(INVENTORY)" && test -n "$(PRICES)" && test -n "$(COST_CONFIG)" || \
		{ echo "Required: PREFIX, INVENTORY, PRICES, COST_CONFIG (see docs/cost-report.md)" >&2; exit 2; }
	@case "$(PREFIX)" in *[!a-zA-Z0-9_-]*|.|..) echo "Invalid artifact PREFIX" >&2; exit 2;; esac
	@$(PYTHON) "$(SCRIPTS)/cost_report.py" --inventory "$(INVENTORY)" --prices "$(PRICES)" \
		--config "$(COST_CONFIG)" $(if $(BILLING),--billing "$(BILLING)",) \
		--output "$(TF_ROOT)/$(PREFIX)-cost-report-v1"

test-cost-report:
	@$(PYTHON) -m unittest discover -s tests -p 'test_cost_report.py' -v

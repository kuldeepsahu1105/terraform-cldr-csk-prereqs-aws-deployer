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

.PHONY: help help-more init-config list-prefixes show-config show-bastion show-outputs \
	init validate fmt fmt-check test plan apply destroy workspace outputs output-json \
	ssh-bastion ice-bastion ssm-bastion docs

.DEFAULT_GOAL := help

help:
	@bash "$(SCRIPTS)/show-help.sh"

help-more:
	@bash "$(SCRIPTS)/show-help-more.sh"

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

test:
	@bash "$(TF_ROOT)/tests/module-architecture.sh"
	@bash "$(TF_ROOT)/tests/ccf-dns-caddy-reload.sh"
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

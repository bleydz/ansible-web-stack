INVENTORY ?= inventories/docker.yml
KEY       ?= .keys/id_ed25519
RELEASE   ?= 1.1.0

LAB  := docker compose -f lab/compose.yml
PLAY := ansible-playbook -i $(INVENTORY) --private-key $(KEY)

.DEFAULT_GOAL := help
.PHONY: help setup setup-cloud up ping deploy check verify test lint down

help: ## Show this help
	@grep -hE '^[a-z0-9-]+:.*## ' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  %-12s %s\n", $$1, $$2}'
	@echo "  ping, deploy, check and verify take INVENTORY= and KEY= to work on other hosts."

setup: ## Install Ansible and the linters into .venv
	python3 -m venv .venv
	.venv/bin/pip install -q -r requirements-dev.txt
	@echo "now run: . .venv/bin/activate"

setup-cloud: ## Install what the AWS, GCP and Azure dynamic inventories need
	ansible-galaxy collection install -r requirements-cloud.yml
	python3 -m pip install -r requirements-cloud.txt

.keys/id_ed25519:
	mkdir -p .keys
	ssh-keygen -q -t ed25519 -N '' -C web-stack-lab -f $@

build:
	mkdir -p build

up: .keys/id_ed25519 build ## Start the three lab hosts
	SSH_PUBLIC_KEY="$$(cat .keys/id_ed25519.pub)" $(LAB) up --build --detach --wait

ping: build ## Check that Ansible can reach every host
	ansible all -i $(INVENTORY) --private-key $(KEY) -m ansible.builtin.ping

deploy: build ## Deploy, or roll back: make deploy RELEASE=1.0.0
	$(PLAY) site.yml -e release=$(RELEASE)

check: build ## Show what deploy would change, without changing it
	$(PLAY) site.yml -e release=$(RELEASE) --check --diff

verify: ## Check the running service through the load balancer
	$(PLAY) verify.yml -e release=$(RELEASE)

test: ## Full test: rollout, idempotence, broken release, rollback (rebuilds the lab)
	tests/e2e.sh

lint: ## yamllint, ansible-lint, syntax check and shellcheck
	yamllint .
	ansible-lint
	ansible-playbook site.yml --syntax-check
	shellcheck tests/*.sh

down: ## Remove the lab hosts
	SSH_PUBLIC_KEY=unused $(LAB) down --volumes
	rm -rf build

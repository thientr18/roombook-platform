# RoomBook: every command you need, in one place. `make` alone lists them.
# Works in Linux, macOS, WSL and Git Bash on Windows (install make: winget install ezwinports.make).
# On AWS (Day 2 on): cloud-up, cloud-down, cost-check; the first time, account-check, aws-profile
# and bootstrap.

SHELL := bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := help

COMPOSE := docker compose
EDGE_PORT ?= 8080
URL := http://localhost:$(EDGE_PORT)
HADOLINT_IMAGE := hadolint/hadolint:v2.17.0
SHELLCHECK_IMAGE := koalaman/shellcheck:v0.11.0

# Build metadata for the local images, so the page footer names the commit you are running.
export APP_VERSION := $(shell node -p "require('./backend/package.json').version" 2>/dev/null || echo 0.0.0)-local
export GIT_SHA := $(shell git rev-parse HEAD 2>/dev/null || echo unknown)
export BUILD_TIME := $(shell date -u +%Y-%m-%dT%H:%M:%SZ)
export EDGE_PORT

.PHONY: help
help: ## List the commands
	@grep -hE '^[a-zA-Z0-9_-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  make %-17s %s\n", $$1, $$2}'

.PHONY: up
up: ## Build and start the whole stack, wait until it is healthy
	@# Named services only: --wait fails on any listed container that exits, even with 0, so the
	@# one-shot migrate and seed are started as dependencies of api instead of by name.
	$(COMPOSE) up --build --detach --wait edge worker
	@$(COMPOSE) ps --all --format 'table {{.Service}}\t{{.Status}}'
	@echo
	@echo "RoomBook is running on $(URL)"
	@echo "Log in as an.nguyen@roombook.local / Demo12345!  or  admin@roombook.local / Admin12345!"

.PHONY: down
down: ## Stop the stack, keep the data
	$(COMPOSE) down

.PHONY: clean
clean: ## Stop the stack and delete its data and local images
	$(COMPOSE) --profile test down --volumes --remove-orphans --rmi local

.PHONY: logs
logs: ## Follow the logs of every service (one service: make logs s=api)
	$(COMPOSE) logs --follow --tail=100 $(s)

.PHONY: ps
ps: ## Show the services and their health
	$(COMPOSE) ps --all

.PHONY: smoke
smoke: ## Check the running stack from outside, with the smoke test that every release has to pass
	@curl -fsS $(URL)/api/version && echo
	@MSYS_NO_PATHCONV=1 $(COMPOSE) --progress quiet run --rm k6 --env URL=http://edge:8080 /tests/smoke.js

.PHONY: test
test: ## Run every backend and frontend test in containers (no local Node.js needed)
	$(COMPOSE) --profile test build backend-test frontend-test
	$(COMPOSE) --profile test run --rm frontend-test
	$(COMPOSE) --profile test run --rm backend-test
	$(COMPOSE) --profile test rm --stop --force postgres-test redis-test

.PHONY: build
build: ## Build the two images for this machine's CPU
	$(COMPOSE) build api web

.PHONY: lint
lint: ## Lint the Dockerfiles, shell scripts and the compose file, like CI does
	docker run --rm -i $(HADOLINT_IMAGE) < backend/Dockerfile
	docker run --rm -i $(HADOLINT_IMAGE) < frontend/Dockerfile
	@# All at once, because the scripts in scripts/ share lib.sh. MSYS_NO_PATHCONV: Git Bash would
	@# turn /repo into a Windows path.
	MSYS_NO_PATHCONV=1 docker run --rm -v "$$PWD:/repo:ro" -w /repo $(SHELLCHECK_IMAGE) $$(git ls-files '*.sh')
	$(COMPOSE) config --quiet && echo "compose.yaml is valid"

# --- AWS -------------------------------------------------------------------------------------
# docs/cloud.md explains the first-time setup. Every command signs in through `aws login`.

TF_DIRS := infra/terraform/foundation infra/terraform/platform

.PHONY: aws-profile
aws-profile: ## Once: the roombook-tf profile that lets Terraform use your aws login session
	aws configure set --profile roombook-tf credential_process "aws configure export-credentials --profile roombook --format process"
	aws configure set --profile roombook-tf region ap-southeast-1
	AWS_PROFILE=roombook-tf aws sts get-caller-identity

.PHONY: account-check
account-check: ## Once per account: may it run this many servers, and a load balancer? Asks AWS if not
	scripts/account-check.sh

.PHONY: bootstrap
bootstrap: ## Once per account: state bucket, then plan and apply foundation/
	scripts/bootstrap.sh

.PHONY: origin-cert
origin-cert: ## Every two years, while parked: a new client certificate for Cloudflare
	scripts/origin-cert.sh

.PHONY: foundation-plan
foundation-plan: ## Show what would change in foundation/ (kept between sessions)
	scripts/tf.sh foundation plan

.PHONY: foundation-apply
foundation-apply: ## Apply foundation/ after showing the plan (asks for yes)
	scripts/tf.sh foundation apply

.PHONY: cloud-up
cloud-up: ## Build the environment on AWS (database from the last snapshot) and wait for the servers
	scripts/cloud-up.sh

.PHONY: cloud-down
cloud-down: ## Destroy everything that bills by the hour (the database leaves a final snapshot), then cost-check
	scripts/cloud-down.sh

.PHONY: release
release: ## Run a release on every server: make release env=staging, then env=production; tag=sha-... rolls back
	scripts/release.sh "$(env)" $(tag)

.PHONY: drill
drill: ## Let something fail while people book, and count what they notice: what=database|cache|mistake
	scripts/drill.sh "$(what)" $(env)

.PHONY: restore-point
restore-point: ## Bring back deleted rows: make restore-point env=production time=2026-12-28T10:41:00+07:00
	scripts/restore.sh "$(env)" "$(time)"

.PHONY: rotate
rotate: ## A new secret, and a release that runs with it: make rotate what=database|jwt env=staging
	scripts/rotate.sh "$(what)" "$(env)"

.PHONY: cost-check
cost-check: ## Fail if anything that bills by the hour is left in the region
	scripts/cost-check.sh

.PHONY: session
session: ## Open a shell on a server through Session Manager (no SSH): make session [id=i-...]
	scripts/session.sh $(id)

.PHONY: evidence
evidence: ## Read from the running environment what docs/evidence claims about AWS (changes nothing)
	scripts/evidence.sh

.PHONY: params
params: ## Which Parameter Store values are still unset (never shows a value)
	scripts/params.sh status

.PHONY: params-generate
params-generate: ## Fill the database passwords, admin passwords and JWT secrets with random values
	scripts/params.sh generate

.PHONY: param-set
param-set: ## Type one value, hidden: make param-set name=/roombook/staging/telegram-bot-token
	@test -n "$(name)" || { echo "usage: make param-set name=/roombook/..."; exit 1; }
	scripts/params.sh set "$(name)"

.PHONY: tf-check
tf-check: ## Format, validate and test both stacks offline; tflint and Trivy too when installed
	terraform fmt -check -recursive infra/terraform
	@for d in $(TF_DIRS); do terraform -chdir=$$d init -backend=false -input=false > /dev/null && terraform -chdir=$$d validate && terraform -chdir=$$d test; done
	@if command -v tflint > /dev/null; then cd infra/terraform && tflint --init > /dev/null && tflint --recursive --config "$$PWD/.tflint.hcl"; else echo "tflint not installed, skipped"; fi
	@if command -v trivy > /dev/null; then trivy config --exit-code 1 --severity HIGH,CRITICAL infra/terraform; else echo "trivy not installed, skipped"; fi

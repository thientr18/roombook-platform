# RoomBook: every command you need, in one place. `make` alone lists them.
# Works in Linux, macOS, WSL and Git Bash on Windows (install make: winget install ezwinports.make).
# Day 2 adds cloud-up, cloud-down and cost-check.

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
	@grep -hE '^[a-zA-Z0-9_-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  make %-10s %s\n", $$1, $$2}'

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
smoke: ## Check the running stack from outside, like a user would
	@curl -fsS $(URL)/api/readyz && echo
	@curl -fsS $(URL)/api/version && echo
	@curl -fsS -o /dev/null -w 'web: HTTP %{http_code}\n' $(URL)/
	@code=$$(curl -s -o /dev/null -w '%{http_code}' $(URL)/metrics); \
	  if [[ $$code == 404 ]]; then echo "metrics: hidden (404)"; else echo "metrics: exposed ($$code)"; exit 1; fi

.PHONY: test
test: ## Run every backend and frontend test in containers (no local Node.js needed)
	$(COMPOSE) --profile test build backend-test frontend-test
	$(COMPOSE) --profile test run --rm frontend-test
	$(COMPOSE) --profile test run --rm backend-test
	$(COMPOSE) --profile test rm --stop --force postgres-test redis-test

.PHONY: build
build: ## Build the two images for this machine's CPU
	$(COMPOSE) build api web

.PHONY: build-arm64
build-arm64: ## Build both images for linux/arm64 (the Graviton server) to check they build
	docker buildx build --platform linux/arm64 --target runtime -t roombook-backend:arm64 backend
	docker buildx build --platform linux/arm64 --target runtime -t roombook-web:arm64 frontend

.PHONY: lint
lint: ## Lint the Dockerfiles, shell scripts and the compose file, like CI does
	docker run --rm -i $(HADOLINT_IMAGE) < backend/Dockerfile
	docker run --rm -i $(HADOLINT_IMAGE) < frontend/Dockerfile
	@# Files go in on stdin, not as a mounted folder: Git Bash rewrites paths that start with /.
	for f in $$(git ls-files '*.sh'); do echo "shellcheck $$f"; docker run --rm -i $(SHELLCHECK_IMAGE) - < "$$f"; done
	$(COMPOSE) config --quiet && echo "compose.yaml is valid"

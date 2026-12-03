# multicloud-aiops — one command per lifecycle step.
#   make up CLOUD=aws      provision EKS (or gcp / azure)
#   make argocd            install Argo CD on the hub (aws) + bootstrap GitOps
#   make register CLOUD=gcp  attach a spoke cluster to the hub
#   make down CLOUD=aws    destroy the cluster (keeps state + CI identity)
SHELL := /bin/bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help

CLOUD     ?= aws
HUB       ?= aws
TF_DIR     = infra/terraform/envs/$(CLOUD)
ARGOCD_NS  = argocd
API_URL   ?= http://localhost:8080

.PHONY: help
help: ## Show targets
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-18s\033[0m %s\n",$$1,$$2}'

# ---------------------------------------------------------------- local dev
.PHONY: dev dev-down test lint fmt
dev: ## Run the full stack locally (docker compose)
	docker compose up --build -d && docker compose ps

dev-down: ## Stop local stack
	docker compose down -v

test: ## Unit tests for all services
	cd apps/api && npm ci && npm test
	cd apps/worker && npm ci && npm test
	cd apps/sentinel && python3 -m venv .venv && .venv/bin/pip install -q -r requirements-dev.txt && .venv/bin/pytest -q

lint: ## Lint Terraform, Helm, Python
	terraform fmt -check -recursive infra/terraform
	helm lint deploy/helm/service
	cd apps/sentinel && .venv/bin/ruff check .

fmt: ## Format Terraform
	terraform fmt -recursive infra/terraform

# ---------------------------------------------------------------- infra
.PHONY: bootstrap-state init plan up down kubeconfig
bootstrap-state: ## One-time: create remote state bucket for CLOUD
	scripts/bootstrap-state.sh $(CLOUD)

init:
	terraform -chdir=$(TF_DIR) init -input=false -backend-config=backend.hcl

plan: init ## terraform plan for CLOUD
	terraform -chdir=$(TF_DIR) plan

up: init ## Provision CLOUD's cluster and fetch kubeconfig (context = CLOUD)
	terraform -chdir=$(TF_DIR) apply -auto-approve
	$(MAKE) kubeconfig CLOUD=$(CLOUD)

kubeconfig: ## Write kubeconfig context named after CLOUD
	eval "$$(terraform -chdir=$(TF_DIR) output -raw kubeconfig_command)"
	kubectl --context $(CLOUD) get nodes -o wide || true

down: init ## Destroy CLOUD's cluster only (state, CI identity survive)
	-kubectl --context $(CLOUD) -n traefik delete svc traefik --wait=true --timeout=120s  # release cloud LB first
	terraform -chdir=$(TF_DIR) destroy -auto-approve -target=module.cluster

# ---------------------------------------------------------------- gitops
.PHONY: argocd argocd-password argocd-ui register secrets sentinel-token status
argocd: ## Install Argo CD on the hub and apply the app-of-apps
	helm repo add argo https://argoproj.github.io/argo-helm >/dev/null && helm repo update argo >/dev/null
	helm upgrade --install argocd argo/argo-cd --kube-context $(HUB) -n $(ARGOCD_NS) --create-namespace \
	  -f deploy/gitops/bootstrap/argocd-values.yaml --wait
	kubectl --context $(HUB) apply -f deploy/gitops/bootstrap/hub-cluster.yaml
	kubectl --context $(HUB) apply -f deploy/gitops/bootstrap/root-app.yaml
	@echo "✅ Argo CD up. UI: make argocd-ui  |  password: make argocd-password"

argocd-password: ## Print initial admin password
	@kubectl --context $(HUB) -n $(ARGOCD_NS) get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo

argocd-ui: ## Port-forward Argo CD UI to https://localhost:8443
	kubectl --context $(HUB) -n $(ARGOCD_NS) port-forward svc/argocd-server 8443:80

register: ## Attach spoke CLOUD (gcp|azure) to the hub with ApplicationSet labels
	@test "$(CLOUD)" != "$(HUB)" || (echo "hub is already registered" && exit 1)
	kubectl --context $(HUB) -n $(ARGOCD_NS) port-forward svc/argocd-server 8443:80 >/dev/null 2>&1 & PF=$$!; \
	  trap "kill $$PF" EXIT; sleep 3; \
	  argocd login localhost:8443 --plaintext --username admin \
	    --password "$$(kubectl --context $(HUB) -n $(ARGOCD_NS) get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)"; \
	  argocd cluster add $(CLOUD) --name $(CLOUD) --label mcaiops=true --label cloud=$(CLOUD) --yes --upsert

secrets: ## Create runtime secrets on all clusters (needs .env with tokens, see .env.example)
	@test -f .env || (echo "copy .env.example to .env first" && exit 1)
	set -a; source .env; set +a; \
	for ctx in aws gcp azure; do \
	  kubectl --context $$ctx get ns >/dev/null 2>&1 || { echo "skip $$ctx (not reachable)"; continue; }; \
	  kubectl --context $$ctx create ns monitoring --dry-run=client -o yaml | kubectl --context $$ctx apply -f -; \
	  kubectl --context $$ctx -n monitoring create secret generic sentinel-webhook \
	    --from-literal=token="$$ALERT_WEBHOOK_TOKEN" --dry-run=client -o yaml | kubectl --context $$ctx apply -f -; \
	done; \
	kubectl --context $(HUB) create ns sentinel --dry-run=client -o yaml | kubectl --context $(HUB) apply -f -; \
	kubectl --context $(HUB) -n sentinel create secret generic sentinel-secrets \
	  --from-literal=ARGOCD_TOKEN="$$ARGOCD_TOKEN" --from-literal=ALERT_WEBHOOK_TOKEN="$$ALERT_WEBHOOK_TOKEN" \
	  --from-literal=ANTHROPIC_API_KEY="$$ANTHROPIC_API_KEY" --from-literal=SLACK_BOT_TOKEN="$$SLACK_BOT_TOKEN" \
	  --from-literal=SLACK_SIGNING_SECRET="$$SLACK_SIGNING_SECRET" --dry-run=client -o yaml | kubectl --context $(HUB) apply -f -

sentinel-token: ## Mint a least-privilege Argo CD API token for Sentinel
	kubectl --context $(HUB) -n $(ARGOCD_NS) port-forward svc/argocd-server 8443:80 >/dev/null 2>&1 & PF=$$!; \
	  trap "kill $$PF" EXIT; sleep 3; \
	  argocd login localhost:8443 --plaintext --username admin \
	    --password "$$(kubectl --context $(HUB) -n $(ARGOCD_NS) get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)" >/dev/null; \
	  argocd account generate-token --account sentinel

status: ## Argo CD apps across all clusters
	kubectl --context $(HUB) -n $(ARGOCD_NS) get applications -o custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status

# ---------------------------------------------------------------- demos
.PHONY: load watch-scale chaos-bad-deploy chaos-fix rollout-status
load: ## k6 load test (API_URL=https://api.aws.example.com)
	k6 run -e API_URL=$(API_URL) load/k6-tasks.js

watch-scale: ## Watch pods + nodes scale during load (CLOUD=...)
	watch -n2 "kubectl --context $(CLOUD) -n apps get hpa,scaledobject,pods -o wide; kubectl --context $(CLOUD) get nodes"

chaos-bad-deploy: ## Ship a release with 30% errors -> canary analysis aborts, Sentinel pages
	yq -i '.env.CHAOS_ERROR_RATE = "0.3"' deploy/gitops/apps/values/api.yaml
	git commit -am "chaos: bad api release (30% 5xx)" && git push

chaos-fix: ## Revert the chaos release
	yq -i '.env.CHAOS_ERROR_RATE = "0"' deploy/gitops/apps/values/api.yaml
	git commit -am "chaos: restore api" && git push

rollout-status: ## Live canary view (needs kubectl argo rollouts plugin)
	kubectl argo rollouts --context $(CLOUD) -n apps get rollout api --watch

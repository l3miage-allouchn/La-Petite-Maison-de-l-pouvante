# La Petite Maison de l'Épouvante — developer entry points
# Run `make help` to list targets.
SHELL := /bin/bash
.DEFAULT_GOAL := help

MODE ?= compose
# Java 25 LTS (Homebrew's default openjdk may be newer and non-LTS)
# (`java_home -v 25` silently returns a newer JDK when 25 is not registered, so check the brew path first.)
BREW_JDK25  := /opt/homebrew/opt/openjdk@25/libexec/openjdk.jdk/Contents/Home
JAVA25_HOME ?= $(if $(wildcard $(BREW_JDK25)),$(BREW_JDK25),$(JAVA_HOME))
COMPOSE       := docker compose --env-file .env
COMPOSE_INFRA := $(COMPOSE) -f docker-compose.infra.yml
COMPOSE_ALL   := $(COMPOSE) -f docker-compose.yml

# Part B (Kubernetes)
KIND_CLUSTER         := petite-maison
ARGOCD_CHART_VERSION := 10.20.12
GITOPS_REVISION      ?= main

define todo
	@echo "⏳ '$@' : à venir en $(1)."
endef

.PHONY: help env bootstrap check-env infra infra-down status logs kafka-demo-event test-catalog test-reco test-frontend test-e2e lint-ci reco-offline reco-replay dev dev-down dev-reset test \
        cluster platform platform-status secrets realm-import local-ca up down demo-broker

help: ## Affiche cette aide
	@grep -E '^[a-zA-Z0-9_-]+:.*?## ' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

env: ## Génère .env avec des secrets aléatoires (ne l'écrase jamais)
	@./scripts/gen-env.sh

bootstrap: env ## Prépare le poste : .env + hooks pre-commit
	pre-commit install

check-env:
	@test -f .env || { echo "❌ .env manquant : lance 'make env'"; exit 1; }

# ---------- Partie A : Docker Compose ----------
infra: check-env ## Démarre l'infrastructure seule (Postgres, Kafka, Valkey, Keycloak, UI Kafka)
	$(COMPOSE_INFRA) up -d --wait
	@$(MAKE) --no-print-directory status

infra-down: ## Arrête l'infrastructure seule
	$(COMPOSE_INFRA) down

dev: check-env ## Démarre toute l'application (infra + 3 services)
	$(COMPOSE_ALL) up -d --build --wait
	@$(MAKE) --no-print-directory status

dev-down: ## Arrête la stack Compose
	$(COMPOSE_ALL) down

dev-reset: ## Arrête la stack Compose et supprime les volumes (données perdues)
	$(COMPOSE_ALL) down -v --remove-orphans

status: ## État des conteneurs
	@$(COMPOSE_ALL) ps --format 'table {{.Service}}\t{{.Status}}\t{{.Ports}}'

logs: ## Suit les logs (S=service pour filtrer)
	$(COMPOSE_ALL) logs -f $(S)

kafka-demo-event: ## Publie un événement product-viewed de test dans Kafka
	@./infra/local/kafka/produce-demo-event.sh

test: test-catalog test-reco test-frontend ## Lance les tests de tous les services

test-catalog: ## catalog-service : tests unitaires + intégration (Testcontainers) + couverture
	cd services/catalog-service && JAVA_HOME=$(JAVA25_HOME) ./mvnw -B verify

test-reco: ## reco-service : ruff + mypy + pytest (unitaires + Testcontainers) + couverture
	cd services/reco-service && uv run ruff check . && uv run ruff format --check . && uv run mypy \
		&& uv run pytest --cov --cov-report=term --cov-report=xml

test-frontend: ## frontend : eslint + tsc + vitest (couverture)
	cd services/frontend && npm ci --no-audit --no-fund && npm run lint && npm run typecheck && npm test

test-e2e: check-env ## frontend : Playwright + axe contre la stack lancée (make dev)
	cd services/frontend && set -a && . ../../.env && set +a \
		&& E2E_PASSWORD="$$KC_USER_NESRINE_PASSWORD" npx playwright test

lint-ci: ## Workflows GitHub Actions : actionlint (syntaxe) + zizmor (sécurité)
	actionlint
	zizmor --offline --min-severity medium .github/

reco-offline: ## Modèle de reco hors-ligne sur les événements de démo (ARGS="--evaluate")
	cd services/reco-service && uv run python -m app.model.offline $(ARGS)

reco-replay: check-env ## Rejoue tout l'historique Kafka pour reconstruire les profils de reco
	@./scripts/reco-replay.sh

# ---------- Partie B : Kubernetes ----------
cluster: ## Crée le cluster Kind (1 control plane + 2 workers), s'il n'existe pas
	@kind get clusters 2>/dev/null | grep -qx $(KIND_CLUSTER) \
	  && echo "ℹ️  cluster $(KIND_CLUSTER) déjà présent" \
	  || kind create cluster --config infra/kind/cluster.yaml --wait 120s
	@kubectl config use-context kind-$(KIND_CLUSTER) >/dev/null

platform: ## Installe Argo CD puis l'app racine GitOps (GITOPS_REVISION=branche, défaut main)
	helm upgrade --install argocd argo-cd --repo https://argoproj.github.io/argo-helm \
	  --version $(ARGOCD_CHART_VERSION) -n argocd --create-namespace \
	  -f gitops/bootstrap/argocd-values.yaml --wait --timeout 10m
	GITOPS_REVISION=$(GITOPS_REVISION) envsubst '$${GITOPS_REVISION}' < gitops/bootstrap/root.yaml | kubectl apply -f -
	@echo "✅ Argo CD synchronise gitops/platform@$(GITOPS_REVISION) — suivi : make platform-status"

platform-status: ## État des Applications Argo CD
	@kubectl get applications -n argocd -o custom-columns='NAME:.metadata.name,WAVE:.metadata.annotations.argocd\.argoproj\.io/sync-wave,SYNC:.status.sync.status,HEALTH:.status.health.status'

secrets: check-env ## Crée/met à jour les Secrets Kubernetes depuis .env (jamais commités)
	@./scripts/k8s-secrets.sh

realm-import: ## Régénère le KeycloakRealmImport depuis le realm Compose
	@./scripts/gen-realm-import.py > gitops/platform/config/keycloak/realm-import.yaml
	@echo "✅ gitops/platform/config/keycloak/realm-import.yaml"

local-ca: ## Exporte la CA locale (cert-manager) dans .local-ca.crt, à approuver sur le Mac
	@kubectl get secret local-ca -n cert-manager -o jsonpath='{.data.ca\.crt}' | base64 -d > .local-ca.crt
	@echo "✅ .local-ca.crt — approuver : sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain .local-ca.crt"

up: cluster secrets platform ## cluster + secrets + platform

down: ## Supprime le cluster Kind (toutes ses données)
	kind delete cluster --name $(KIND_CLUSTER)

# ---------- Démos ----------
demo-broker: ## Benchmark Kafka vs RabbitMQ (MODE=compose|k8s)
	$(call todo,phase 9)

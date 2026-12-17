#!/usr/bin/env bash
# Creates or updates the Kubernetes Secrets of the platform from .env (never committed, ADR-024).
# Idempotent: `kubectl create --dry-run=client -o yaml | kubectl apply -f -`.
# Values are passed through files in a private temp dir, never on the command line (visible in `ps`).
set -euo pipefail

cd "$(dirname "$0")/.."
[[ -f .env ]] || { echo "❌ .env absent : lance 'make env' d'abord." >&2; exit 1; }

set -a
# shellcheck disable=SC1091
source .env
set +a

: "${GRAFANA_ADMIN_PASSWORD:?absent de .env : ajoute GRAFANA_ADMIN_PASSWORD=<valeur> (voir .env.example)}"

tmp="$(mktemp -d)"
chmod 700 "$tmp"
trap 'rm -rf "$tmp"' EXIT

LABEL="app.kubernetes.io/managed-by=make-secrets"

ensure_ns() {
  kubectl create namespace "$1" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
}

# secret <namespace> <name> <type> key=VALUE...
secret() {
  local ns="$1" name="$2" type="$3"; shift 3
  local args=() kv key
  for kv in "$@"; do
    key="${kv%%=*}"
    printf '%s' "${kv#*=}" >"$tmp/$key"
    args+=("--from-file=$key=$tmp/$key")
  done
  ensure_ns "$ns"
  kubectl create secret generic "$name" -n "$ns" --type="$type" "${args[@]}" \
    --dry-run=client -o yaml \
    | kubectl label --local -f - "$LABEL" -o yaml \
    | kubectl apply -f - >/dev/null
  rm -f "${tmp:?}"/*
  echo "  ✓ $ns/$name"
}

echo "🔐 Secrets Kubernetes depuis .env"

# Databases (CloudNativePG initdb owner, basic-auth format)
secret petite-maison catalog-db-app kubernetes.io/basic-auth \
  "username=${CATALOG_DB_USER}" "password=${CATALOG_DB_PASSWORD}"
secret keycloak keycloak-db-app kubernetes.io/basic-auth \
  "username=${KEYCLOAK_DB_USER}" "password=${KEYCLOAK_DB_PASSWORD}"

# Valkey ACL user "default"
secret petite-maison valkey-users Opaque "default=${VALKEY_PASSWORD}"

# Keycloak: bootstrap admin + realm placeholders (frontend served on https://shop.localhost in the cluster)
secret keycloak keycloak-bootstrap-admin kubernetes.io/basic-auth \
  "username=${KC_BOOTSTRAP_ADMIN_USERNAME}" "password=${KC_BOOTSTRAP_ADMIN_PASSWORD}"
secret keycloak keycloak-realm Opaque \
  "KC_FRONTEND_URL=https://shop.localhost" \
  "KC_FRONTEND_CLIENT_SECRET=${KC_FRONTEND_CLIENT_SECRET}" \
  "KC_USER_NESRINE_PASSWORD=${KC_USER_NESRINE_PASSWORD}" \
  "KC_USER_ADMIN_PASSWORD=${KC_USER_ADMIN_PASSWORD}"

# Grafana admin
secret monitoring grafana-admin Opaque \
  "admin-user=admin" "admin-password=${GRAFANA_ADMIN_PASSWORD}"

echo "✅ Secrets à jour (label $LABEL)."

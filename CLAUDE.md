# CLAUDE.md — mémoire du projet

Projet d'école « La Petite Maison de l'Épouvante » : tranche verticale e-commerce
(consultation produit → événement Kafka → recommandations) démontrant une chaîne DevSecOps complète.
Dépôt : https://github.com/l3miage-allouchn/La-Petite-Maison-de-l-pouvante (public, branche `main`).

## Équipe
- Propriétaire du dépôt : DevOps / Kubernetes.
- Binôme : data scientist, propriétaire de `services/reco-service/app/model/` (ne pas modifier sans raison ; respecter l'interface `recommend(user_id, k)` / `similar(product_id, k)`).

## Méthode
- Travail **phase par phase** (voir README). En fin de phase : bilan, commandes de vérification, push, **attendre validation**.
- Partie A (phases 0-5) = Docker Compose ; partie B (6-10) = Kubernetes. Aucun manifest K8s avant la phase 6.
- Mettre à jour ce fichier et `docs/DECISIONS.md` (ADR) à chaque décision.

## Conventions
- Code, identifiants, commits : **anglais**. Docs (README, docs/) : **français**.
- Commits : Conventional Commits (`feat:`, `fix:`, `ci:`, `chore:`, `docs:`, `test:`), petits et fréquents.
  Aucune mention de Claude (pas de trailer `Co-Authored-By`, pas de « Generated with Claude Code » dans les PR).
- Images de base officielles avec tag précis, jamais `latest`. Conteneurs **non root**.
- GitHub Actions épinglées par **SHA complet** + version en commentaire.
- Interdits : Helm/images Bitnami, ingress-nginx, Secret K8s commité, conteneurs root.
- Requests/limits partout ; 1 réplique Kafka/Keycloak/PostgreSQL ; heaps JVM bornés (budget 16 Go).

## Secrets
- Local : `.env` (ignoré) ← `.env.example` (commité, valeurs `change-me`).
- CI : secrets GitHub. Cluster : `make secrets` (kubectl create secret --from-env-file, dry-run | apply). Jamais dans Git.

## Environnement du poste
- macOS Apple Silicon (arm64), 16 Go, Docker Desktop → images **multi-arch** (amd64 + arm64).
- Java : Homebrew par défaut = 27 (non LTS). Utiliser Java 25 :
  `export JAVA_HOME=/opt/homebrew/opt/openjdk@25/libexec/openjdk.jdk/Contents/Home`

## Commandes
```bash
make help          # liste des cibles
make bootstrap     # .env (secrets aléatoires via scripts/gen-env.sh) + pre-commit install
make infra         # infra Compose (attend healthy) ; make dev-reset pour repartir de zéro
make kafka-demo-event
pre-commit run --all-files
gitleaks git -v    # scan de tout l'historique
```

## Infra locale (phase 1)
- Images : postgres:18.7-alpine, apache/kafka:4.4.0, valkey/valkey:9.1.3-alpine,
  quay.io/keycloak/keycloak:26.8.2, ghcr.io/kafbat/kafka-ui:v1.5.0.
- Réseau `pme-net`. Kafka : listener interne `kafka:19092`, externe `localhost:${KAFKA_HOST_PORT}`.
- Keycloak : issuer `http://localhost:8080/realms/petite-maison` ; depuis les conteneurs, JWKS via
  `http://keycloak:8080/realms/petite-maison/protocol/openid-connect/certs` (backchannel dynamique).
- Realm importé seulement si absent : après modification du JSON → `make dev-reset`.
- Placeholders `${VAR}` dans le realm, résolus depuis l'environnement du conteneur Keycloak.
- Poste de dev : 5432 et 6379 déjà pris → `.env` local utilise 5433 / 6380.
- macOS : `export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"` si credential helper introuvable.

## catalog-service (phase 2)
- Spring Boot 4.2.0 (Maven 3.10.3), Java 25 LTS, package `fr.petitemaison.catalog` ; Jackson 3 (`tools.jackson.*`).
- Boot 4 : annotations de test dans `org.springframework.boot.webmvc.test.autoconfigure` et
  `org.springframework.boot.micrometer.metrics.test.autoconfigure` (`@AutoConfigureMetrics` pour /actuator/prometheus en test).
- Profils : `local` (défaut, port 8081, logs texte), `docker` (hôtes Compose, logs JSON ECS), `test` (IT).
- Tests : `*Test` = surefire (unitaires), `*IT` = failsafe (Testcontainers, mêmes images que Compose).
  JaCoCo agrège les deux ; seuil 70 % lignes dans `mvn verify`.
- Kafka : `delivery.timeout.ms >= linger.ms + request.timeout.ms` sinon le producteur ne se construit pas.
- Publication asynchrone (`@Async`, threads virtuels) + préchauffage des métadonnées au démarrage.
- Ids produits = slugs (`fig-orc-evil-ed`), validés par regex côté API et contrainte CHECK en base.
- `make test-catalog` force Java 25 (`java_home -v 25` renvoie 27 en silence sur ce poste).

## reco-service (phase 3)
- Python 3.15, uv (`uv.lock` commité, `uv sync --frozen` dans l'image), FastAPI lancé en factory :
  `uvicorn app.main:create_app --factory`. Image `python:3.15.3-slim-trixie` + `ghcr.io/astral-sh/uv:0.13.15`.
- Couches : `app/model/` (binôme, interface `Recommender`), `app/store/` (FeatureStore Valkey + mémoire),
  `consumer.py` (aiokafka), `api/routes.py`, `catalog_sync.py` (import périodique du catalogue).
- Dédoublonnage : `is_event_seen` avant, `mark_event_seen` **après** `update()` (sinon un échec transitoire
  serait pris pour un doublon et l'événement perdu).
- Tests : `tests/unit` (store mémoire, JWT signés par une clé RSA de test) et `tests/integration`
  (marqueur `integration`, Kafka `apache/kafka:4.4.0` en conteneur générique avec listener interne `BROKER`
  pour la CLI, car le module Kafka de testcontainers-python ne supporte que les images Confluent).
- Audience JWT `catalog-api` (même audience que le catalogue, ajoutée par le mapper du client `frontend`).
- `make reco-replay` : stop → suppression `reco:*` → reset offsets → restart.

## frontend (phase 4)
- Next.js 16.5.0, TypeScript 6.0.3 (App Router, `src/proxy.ts` remplace middleware), React 19.3, Auth.js `next-auth@5.0.0-beta.32`.
  Image `node:26.15.0-alpine3.24` (Node 26 LTS, aussi en local : `/opt/homebrew/opt/node@26/bin`), sortie standalone, UID 10001.
- npm 11 : scripts d'installation bloqués par défaut, `allowScripts` dans package.json (fsevents refusé).
- Jetons uniquement côté serveur (`getToken`), session client = `sub`. Endpoints Keycloak explicites :
  auth sur l'issuer public, token/userinfo/refresh sur `KEYCLOAK_INTERNAL_ISSUER` (ADR-016).
- CSP nonce par requête ; `form-action` doit contenir l'origine Keycloak.
- `productIndex` utilise la liste (jamais le détail, qui publierait de fausses vues).
- Accueil/reco : une API en panne vide le bloc, ne renvoie jamais 500.
- Tests : `make test-frontend` (vitest), `make test-e2e` (Playwright + axe, stack lancée, `workers: 1`).
- Couleur des liens `#EC6A7F` : `#B3122E` ne passe pas le contraste AA sur fond sombre.
- Healthcheck catalog : start-period 120 s (JVM lente quand les builds tournent en parallèle).

## CI (phase 5)
- Workflows : `ci-<svc>.yml` (changes → quality → security → container → gate), `e2e.yml`, réutilisables
  `_security.yml` / `_container.yml`, action locale `.github/actions/changed` (filtre par job, ADR-019).
- Checks requis sur `main` : `gate-catalog-service`, `gate-reco-service`, `gate-frontend`, `gate-e2e`.
- Trivy : `trivy-action` v0.36.0 (SHA), binaire v0.77.0 ; jamais trivy 0.69.4–0.69.6 (malveillants).
- Multi-arch : runners natifs `ubuntu-24.04` + `ubuntu-24.04-arm`, push par digest, manifeste tag = SHA court.
- Sonar : org `l3miage-allouchn`, projets `l3miage-allouchn_pme-<svc>` ; secret `SONAR_TOKEN` (docs/CI.md).
- Résoudre un SHA d'action : `gh api repos/<owner>/<repo>/commits/<tag> --jq .sha`.
- `make lint-ci` = actionlint + zizmor. Dependabot `cooldown` 7 jours.
- Catalog : `-Xlint:all` + failOnWarning ; lz4-java / snappy-java forcés (CVE via kafka-clients).
- Docker Desktop est parfois quitté depuis son interface : vérifier `docker info` avant un test local.

## Kubernetes (phase 6, docs/KUBERNETES.md)
- Kind 0.33.0, node `kindest/node:v1.37.0@sha256:a1ed56cf…` (digest dans infra/kind/cluster.yaml), 1 CP + 2 workers.
- `make up [GITOPS_REVISION=branche]` = cluster + secrets + platform ; `make platform-status` ; `make down`.
- Argo CD (chart 10.20.12) installé par Helm, puis app of apps `gitops/platform/apps` (vagues -1 à 5, ADR-024).
  Charts tiers en multi-source (`$values/gitops/platform/values/<app>.yaml`) ; ressources maison dans `gitops/platform/config/`.
- Traefik 43.3.0 en contrôleur Gateway API v1.7.0, NodePort 30080/30443 → 127.0.0.1:80/443. Gateway `web` (ns traefik),
  routes seulement depuis les namespaces labellisés `petite-maison.fr/gateway-access: "true"`.
- CA locale cert-manager (`ClusterIssuer local-ca`) ; certificat `localhost-tls` : shop/auth/argocd/grafana.localhost.
- Strimzi 1.4.0 (API v1) : Kafka `events` dans ns `kafka`, bootstrap `events-kafka-bootstrap.kafka.svc:9092`.
- CNPG 1.31.0 : `catalog-db` (petite-maison) et `keycloak-db` (keycloak), image fixée `postgresql:18.7-minimal-trixie` (défaut opérateur = 19).
- Keycloak operator 26.8.3 (manifests bruts : 4 CRD, dont OIDC/SAML clients, sinon crash), CR v2beta1 avec `startOptimized: false` (image officielle non pré-buildée), `https://auth.localhost`, interne `keycloak-service.keycloak.svc:8080`.
  Realm : `make realm-import` régénère le KeycloakRealmImport depuis le JSON Compose (ne pas éditer à la main).
- Secrets : `scripts/k8s-secrets.sh` (valeurs via fichiers temporaires, label managed-by=make-secrets). Nouvelle variable `GRAFANA_ADMIN_PASSWORD`.
- Valeurs Traefik : `service.spec.type`, `log`/`accessLog` (pas `logs`). Vérifier un chart : `helm template … -f values/x.yaml`.
- metrics-server 3.14.0 (`--kubelet-insecure-tls`). Au repos : environ 8,2 Go et 1 CPU.
- Le Kubernetes intégré de Docker Desktop (cluster `desktop`, autre projet de l'utilisatrice) a été **arrêté sans être supprimé**
  (conteneurs cachés via `docker -H unix://~/Library/Containers/com.docker.docker/Data/docker.raw.sock`, restart=no) : il occupait 80/443.
- Après un changement du CR Keycloak, un pod en CrashLoop bloque le rollout du StatefulSet : supprimer `keycloak-0`.
- pre-commit `check-yaml` exclut `gitops/platform/apps/templates/` (templates Helm).

## Mises à jour de dépendances (ADR-023)
- LTS uniquement pour les runtimes (Java 25, Node 26). Dependabot ignore les majeures Temurin.
- TypeScript ≥ 6.1 et ESLint 10 ignorés tant que typescript-eslint / eslint-config-next ne les supportent pas.
- Cooldown 7 jours respecté aussi à la main (ex. uv 0.13.15 et pas 0.13.17, sortie la veille).

## Choix déjà actés
Voir `docs/DECISIONS.md` (ADR-001 à ADR-026).

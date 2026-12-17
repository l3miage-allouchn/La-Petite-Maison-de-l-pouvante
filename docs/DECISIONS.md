# Journal des décisions d'architecture (ADR)

Format court : contexte → décision → conséquences. Statuts : *proposé*, *accepté*, *remplacé*.

---

## ADR-001 — Monorepo

- **Statut** : accepté (phase 0)
- **Contexte** : 3 services, l'infrastructure et le GitOps sont développés par une équipe de deux.
- **Décision** : un seul dépôt (`services/`, `infra/`, `gitops/`, `demos/`, `docs/`). Les workflows CI sont filtrés par chemin.
- **Conséquences** : une seule source de vérité et des changements transverses atomiques. ArgoCD lit le même dépôt, et la CI commitera les tags d'image dans `gitops/`.

## ADR-002 — Secrets : `.env` local et Secrets Kubernetes natifs

- **Statut** : accepté (phase 0)
- **Contexte** : aucun secret ne doit entrer dans Git, et l'outillage doit rester simple pour une démo locale.
- **Décision** : un `.env` ignoré par Git (modèle `.env.example` commité). En CI, des secrets GitHub. Dans le cluster, `make secrets` crée des Secrets Kubernetes à partir du `.env`. Gitleaks tourne en pre-commit et en CI, avec la push protection de GitHub.
- **Conséquences** : pas de rotation automatique ni de chiffrement au repos des Secrets (etcd Kind). La cible de production (External Secrets avec OpenBao) sera décrite dans `docs/SECURITY.md`.

## ADR-003 — Images multi-architecture (amd64 + arm64)

- **Statut** : accepté (phase 0)
- **Contexte** : le poste de développement est un Mac Apple Silicon (arm64), alors que les runners GitHub sont en amd64.
- **Décision** : Buildx publie des images multi-arch (`linux/amd64,linux/arm64`). Cosign signe l'index.
- **Conséquences** : le build CI est plus long (QEMU), mais les images tournent nativement dans Kind sur le Mac.

## ADR-004 — Interface Kafka : Kafbat UI

- **Statut** : accepté (phase 0)
- **Contexte** : il faut visualiser les messages pendant les démos.
- **Décision** : Kafbat UI (licence Apache 2.0, image officielle `ghcr.io/kafbat/kafka-ui`), plutôt que Redpanda Console (licence BSL).
- **Conséquences** : licence permissive. Outil limité au mode Compose et aux démos.

## ADR-005 — Résolution de l'issuer OIDC (Keycloak)

- **Statut** : accepté pour Compose (phase 1, vérifié) ; volet Kubernetes en phase 6
- **Contexte** : le navigateur et les conteneurs ne voient pas Keycloak à la même adresse (`localhost:8080` contre `keycloak:8080` ; `auth.localhost` pointe vers 127.0.0.1 dans un pod). L'issuer des JWT doit pourtant être unique.
- **Décision** : en Compose, `KC_HOSTNAME` fixe l'issuer public, et les services valident cet issuer tout en récupérant les clés JWKS par l'URL interne. Sur Kind, une règle de réécriture CoreDNS envoie `auth.localhost` vers le service Traefik, et la CA locale est montée dans les pods.
- **Conséquences** : la configuration des services sépare `issuer-uri` et `jwk-set-uri`.

## ADR-006 — Création des topics Kafka par un conteneur `kafka-init`

- **Statut** : accepté (phase 1)
- **Contexte** : l'auto-création des topics est désactivée, pour maîtriser partitions et réplication. Les topics doivent exister avant que les services démarrent. Or `docker compose up --wait` échoue si un conteneur s'arrête, même avec le code 0.
- **Décision** : un conteneur `kafka-init` (même image que Kafka) crée les topics de façon idempotente (`--if-not-exists`), écrit un fichier marqueur puis reste en veille. Son healthcheck vérifie ce marqueur.
- **Conséquences** : les services pourront déclarer `depends_on: kafka-init: service_healthy`. Le coût est négligeable (environ 2 Mo de RAM). Sur Kubernetes, ce rôle reviendra aux ressources `KafkaTopic` de Strimzi.

## ADR-007 — Client `dev-cli` (password grant), local uniquement

- **Statut** : accepté (phase 1)
- **Contexte** : il faut obtenir un JWT en ligne de commande pour tester les API (phases 2 et 3) avant que le frontend existe.
- **Décision** : un client public `dev-cli`, limité au *Direct Access Grant*, dans le realm local. Le client `frontend`, lui, utilise exclusivement Authorization Code avec PKCE (S256).
- **Conséquences** : le password grant est déconseillé (OAuth 2.1). Ce client sera supprimé du realm déployé sur Kubernetes.

## ADR-008 — Ports liés à 127.0.0.1 et configurables

- **Statut** : accepté (phase 1)
- **Contexte** : les ports d'infrastructure (5432, 6379…) peuvent déjà être pris sur un poste, et Kafbat UI n'a pas d'authentification.
- **Décision** : tous les ports publiés sont liés à `127.0.0.1`. Les ports côté hôte sont surchargeables dans `.env` (`*_HOST_PORT`). Les conteneurs communiquent par le réseau dédié `pme-net`.
- **Conséquences** : rien n'est exposé sur le réseau local. Un conflit de port se règle sans toucher au code.

## ADR-009 — Publication de `product-viewed` asynchrone, au plus une fois côté HTTP

- **Statut** : accepté (phase 2)
- **Contexte** : la consultation d'une fiche produit ne doit jamais ralentir ni échouer à cause de Kafka.
- **Décision** : l'événement est envoyé par une méthode `@Async`, sur des threads virtuels. Le producteur est idempotent (`acks=all`, `enable.idempotence=true`), le temps d'attente borné (`max.block.ms=10 s`) et les métadonnées préchargées au démarrage. Un échec incrémente `product_events_publish_failures_total` et est journalisé, sans donnée personnelle.
- **Conséquences** : la page reste disponible si Kafka est en panne. En contrepartie, un événement peut être perdu, ce qui est acceptable pour des recommandations. Le motif *transactional outbox* est la cible si l'on a besoin de garanties plus fortes (commandes, paiements).

## ADR-010 — Identifiants produits lisibles (slugs)

- **Statut** : accepté (phase 2)
- **Contexte** : les identifiants apparaissent dans les URL (`/produit/[id]`), les événements Kafka, les profils Valkey et les démos.
- **Décision** : des slugs (`fig-orc-evil-ed`) validés par `^[a-z0-9][a-z0-9-]{0,63}$`, côté API comme en base (contrainte CHECK).
- **Conséquences** : URL et événements restent lisibles pendant la soutenance, et la validation stricte bloque les entrées malveillantes. Il faudra gérer l'unicité des slugs lors de futures créations de produits (back-office, hors périmètre).

## ADR-011 — Journalisation structurée et corrélation

- **Statut** : accepté (phase 2)
- **Contexte** : il faut suivre une requête du frontend jusqu'au consommateur Kafka dans Loki (phase 8).
- **Décision** : logs JSON au format ECS (`logging.structured.format.console=ecs`). L'en-tête `X-Correlation-Id` est validé (sinon régénéré, contre l'injection de logs), placé dans le MDC, renvoyé dans la réponse et copié dans les headers Kafka (`correlation_id`). Le log par défaut de Spring Kafka, qui contient la charge utile complète, est désactivé.
- **Conséquences** : une seule requête Loki suffit pour suivre un parcours. Aucun identifiant utilisateur n'apparaît dans les logs applicatifs.

## ADR-012 — Modèle de recommandation isolé derrière une interface et un registre

- **Statut** : accepté (phase 3)
- **Contexte** : la data scientist doit pouvoir remplacer l'algorithme sans toucher au consommateur, à l'API ni à la sécurité.
- **Décision** : une interface abstraite `Recommender` (`update`, `recommend`, `similar`), un registre choisi par la variable `RECO_MODEL`, et un `FeatureStore` en deux implémentations (Valkey et mémoire). Un bac à sable hors-ligne (`app/model/offline.py`) mesure HitRate@k et MRR@k sur un jeu d'événements de démo.
- **Conséquences** : le modèle s'expérimente sans Docker, et changer de modèle revient à changer une variable d'environnement. Le modèle de base (co-occurrence et affinité, pondérées par la récence) sert de référence chiffrée : HitRate@4 = 0,50.

## ADR-013 — Synchronisation périodique du catalogue dans reco-service

- **Statut** : accepté (phase 3)
- **Contexte** : à partir des seuls événements, un produit jamais consulté ne peut jamais être recommandé (démarrage à froid côté produit).
- **Décision** : reco-service importe le catalogue (`GET /api/catalog/products`, paginé) au démarrage puis toutes les 10 minutes. Chaque produit est enregistré avec une popularité de 0. Un échec n'empêche ni le démarrage ni le service.
- **Conséquences** : tous les produits peuvent être recommandés via l'affinité de catégorie ou d'univers. Cela crée une dépendance réseau faible reco → catalogue, à autoriser explicitement dans les NetworkPolicy (phase 7).

## ADR-014 — Sémantique de consommation : au moins une fois, DLQ, dédoublonnage

- **Statut** : accepté (phase 3)
- **Contexte** : il ne faut ni perdre d'événements ni bloquer le flux sur un message corrompu.
- **Décision** : commit manuel des offsets après traitement. Un message invalide (JSON ou schéma) part dans `catalog.product-viewed.dlq` avec ses en-têtes d'origine, plus `dlq_reason` et `dlq_source`. Une erreur transitoire (Valkey indisponible) déclenche des nouvelles tentatives avec backoff, sans commit. Le dédoublonnage par `event_id` (TTL 24 h) n'est marqué qu'une fois le traitement réussi.
- **Conséquences** : pas de perte en cas de panne de Valkey, puisque le lag Kafka absorbe le retard (alerte prévue en phase 8). Un rejeu complet reste possible (`make reco-replay`) grâce à la rétention Kafka. C'est l'un des arguments de la comparaison Kafka/RabbitMQ (phase 9).

## ADR-015 — Frontend : jetons côté serveur uniquement (Auth.js v5)

- **Statut** : accepté (phase 4)
- **Contexte** : un jeton d'accès exposé au JavaScript du navigateur peut être volé par une faille XSS.
- **Décision** : Next.js rend les pages côté serveur et appelle lui-même catalog-service et reco-service. Auth.js v5 (`next-auth@5.0.0-beta.32`, seule version compatible Next 16 ; la v4 n'est plus maintenue) conserve les jetons dans un cookie de session chiffré, HttpOnly. La session exposée au client ne contient que le `sub`. Le rafraîchissement du jeton est fait côté serveur.
- **Conséquences** : aucun jeton dans le navigateur, aucun CORS à ouvrir sur les API. Dépendance à une version bêta, épinglée exactement et suivie par Dependabot.

## ADR-016 — Endpoints Keycloak explicites (pas de découverte OIDC)

- **Statut** : accepté (phase 4)
- **Contexte** : sous Compose, le navigateur joint Keycloak via `localhost:8080` tandis que le conteneur frontend le joint via `keycloak:8080` (voir ADR-005). La découverte OIDC renverrait des URL inaccessibles pour l'un ou l'autre.
- **Décision** : l'URL d'autorisation utilise l'issuer public ; les URL de jeton, userinfo et de rafraîchissement utilisent l'issuer interne. L'issuer attendu dans les jetons reste l'URL publique.
- **Conséquences** : fonctionne sans bricolage DNS sous Compose. En Kubernetes (phase 7), les deux variables pointeront vers `https://auth.localhost` (ou le service interne pour le backchannel).

## ADR-017 — CSP stricte avec nonce, styles en `unsafe-inline`

- **Statut** : accepté (phase 4)
- **Contexte** : la CSP est la principale défense contre le XSS ; Next.js injecte des scripts inline.
- **Décision** : nonce aléatoire par requête (généré dans `proxy.ts`) pour `script-src` avec `strict-dynamic` ; `form-action` limité à `'self'` et à l'origine Keycloak (les navigateurs appliquent `form-action` aux redirections du formulaire de connexion) ; `frame-ancestors 'none'`. `style-src` garde `'unsafe-inline'` (styles injectés par Next/next-font), risque faible sans exécution de script.
- **Conséquences** : pages rendues dynamiquement (pas de cache statique), acceptable pour la démo. Le scan ZAP (phase 5) vérifiera les en-têtes.

## ADR-018 — Tests de bout en bout sur la stack réelle, un seul worker

- **Statut** : accepté (phase 4)
- **Contexte** : le parcours démontré traverse Keycloak, le catalogue, Kafka et la reco ; des tests avec mocks ne le prouveraient pas.
- **Décision** : Playwright cible la stack Compose lancée (`make test-e2e`) ; le mot de passe de l'utilisateur de test vient de `.env`. Les tests tournent sur un seul worker : une seule stack partagée sur un poste de 16 Go, et Keycloak en mode dev compile son thème à la première connexion. axe-core sert d'indicateur RGAA automatisé (WCAG 2.1 A/AA).
- **Conséquences** : environ 25 s pour 12 tests, déterministes. En CI (phase 5), la même suite tournera contre la stack démarrée dans le runner.

## ADR-019 — Filtrage par chemin au niveau des jobs, gates requises

- **Statut** : accepté (phase 5)
- **Contexte** : un workflow filtré par `on.paths` ne démarre pas quand son service n'a pas changé ; ses checks restent alors « en attente » et bloquent toute PR s'ils sont requis par la protection de `main`.
- **Décision** : les workflows se déclenchent toujours. Un premier job `changes` (action locale `.github/actions/changed`, simple `git diff`, sans action tierce) décide si le service a changé, et les autres jobs sont sautés sinon. Un job final `gate-<svc>` (`if: always()`) réussit si tout a réussi ou a été sauté ; seules les gates sont des checks requis.
- **Conséquences** : protection de branche fiable et pipeline limité au service touché. Coût : un job de quelques secondes par workflow et par push.

## ADR-020 — Images multi-arch construites sur runners natifs

- **Statut** : accepté (phase 5)
- **Contexte** : le poste est en arm64 (Kind en phase 7) et la CI en amd64. Sous QEMU, les builds Maven et Next.js prennent plusieurs fois plus de temps ; le build Next.js embarque des modules natifs (`sharp`), ce qui interdit de compiler sur une architecture pour livrer l'autre.
- **Décision** : une matrice de jobs par plateforme (`ubuntu-24.04` et `ubuntu-24.04-arm`, gratuits pour un dépôt public). Chaque job pousse son image par digest ; un job `publish` assemble le manifeste multi-arch, tagué par le SHA court, puis le signe. Sur les PR, seul amd64 est construit et scanné.
- **Conséquences** : aucun changement de Dockerfile, des builds rapides, et une signature portant sur l'index multi-arch (`--recursive` signe aussi chaque plateforme).

## ADR-021 — Trivy : version post-incident et SBOM produit par Trivy

- **Statut** : accepté (phase 5)
- **Contexte** : compromission de `aquasecurity/trivy-action` et `setup-trivy` en mars 2026 (CVE-2026-33634 : tags réécrits, secrets CI exfiltrés).
- **Décision** : `trivy-action` v0.36.0, release immuable, épinglée par SHA ; elle utilise `setup-trivy` au commit sain `3fb12ec` (v0.2.6), et le binaire est fixé en v0.77.0. Le SBOM CycloneDX est généré par Trivy depuis l'image scannée : un outil de moins dans la chaîne. Échec sur HIGH/CRITICAL **corrigeables** uniquement (`ignore-unfixed`). Dependabot attend 7 jours (`cooldown`) avant de proposer une nouvelle version.
- **Conséquences** : un correctif de sécurité arrive au plus tôt 7 jours après sa publication, sauf mise à jour manuelle. Les CVE sans correctif disponible ne bloquent pas, mais restent visibles dans les rapports.

## ADR-022 — Correctifs de dépendances transitives et durcissement des en-têtes

- **Statut** : accepté (phase 5)
- **Contexte** : le premier scan Trivy a relevé 3 CVE HIGH corrigeables dans `lz4-java` 1.11.2 et `snappy-java` 1.1.10.7, tirées par `kafka-clients`, y compris en 4.4.0. ZAP a signalé `worker-src` non défini, ainsi que CORP et COEP absents.
- **Décision** : Spring Boot 4.1.3 (dernier patch de la 4.1 ; la 4.2.0 est reportée) et versions corrigées imposées par `dependencyManagement` (lz4-java 1.11.4, snappy-java 1.1.10.12), à retirer quand Kafka les embarquera. Frontend : toutes les directives CSP explicites, `Cross-Origin-Resource-Policy: same-origin` et `Cross-Origin-Embedder-Policy: require-corp` (toutes les ressources sont de même origine). Règles ZAP (`.zap/rules.tsv`) : les contrôles déjà respectés sont bloquants (`FAIL`). « Absence of Anti-CSRF Tokens » est ignoré, car c'est un faux positif : formulaire de recherche en GET, et Server Actions protégées par contrôle d'origine.
- **Conséquences** : une régression sur ces en-têtes fait échouer `e2e.yml`. Le lint Java (`-Xlint:all`, avertissements traités comme erreurs) a imposé deux corrections mineures.

## ADR-023 — Politique de mise à jour des dépendances

- **Statut** : accepté (phase 5)
- **Contexte** : 18 PR Dependabot se sont accumulées en un mois, dont plusieurs versions majeures (Java 27, Node 26, Python 3.15, TypeScript 7, ESLint 10, Spring Boot 4.2).
- **Décision** :
  - Les runtimes suivent uniquement les versions **LTS** : Java 25 (Temurin 27 n'est pas LTS, majeures ignorées par Dependabot), Node 26 « Lithium » (LTS depuis octobre 2026). Python 3.15 est adopté (version stable, support jusqu'en 2031).
  - Une majeure n'est adoptée que si **tout l'outillage suit**. TypeScript 7 compile le projet, mais typescript-eslint (peer `<6.1`) et les plugins d'eslint-config-next (peer `eslint ^9`) ne le supportent pas encore : on passe en TypeScript 6.0.3 et on reste sur ESLint 9, avec une exclusion Dependabot documentée.
  - Le délai de 7 jours s'applique aussi aux mises à jour manuelles.
  - npm 11 bloque les scripts d'installation : la liste d'autorisation est explicite dans `package.json` (`allowScripts`).
  - Les mises à jour sont regroupées dans une PR par lot, validée par la CI. Les PR Dependabot correspondantes sont fermées.
- **Conséquences** : moins de bruit et pas de perte du lint. Il faut revérifier TypeScript 7 et ESLint 10 quand `eslint-config-next` élargira ses dépendances.

## ADR-024 — Plateforme GitOps : app of apps Argo CD avec vagues de synchronisation

- **Statut** : accepté (phase 6)
- **Contexte** : une quinzaine de composants (CRD, opérateurs, puis leurs ressources) doivent s'installer dans un ordre précis sur un cluster neuf, sans commande manuelle hormis l'amorçage.
- **Décision** :
  - Seul Argo CD est installé par Helm depuis le poste (`make platform`, chart `argo-cd` 10.20.12). Il applique ensuite l'Application racine `platform`, qui pointe vers le chart local `gitops/platform/apps` : une Application par composant.
  - L'ordre suit les `sync-wave` : -1 namespaces → 0 CRD Gateway API, cert-manager, kube-prometheus-stack, metrics-server → 1 Traefik, CA locale → 2 Gateway, opérateurs (Strimzi, CloudNativePG, Keycloak, Kyverno) → 3 Kafka, PostgreSQL, Valkey, route Argo CD → 4 Keycloak → 5 Loki, Alloy, route Grafana. Un health check Lua sur `Application` fait attendre chaque vague.
  - Les charts tiers utilisent des sources multiples : chart officiel épinglé, plus valeurs dans `gitops/platform/values/`. Les ressources propres au projet sont des kustomizations dans `gitops/platform/config/`.
  - La branche suivie se règle par `GITOPS_REVISION` (défaut `main`), pour tester une branche de bout en bout avant la fusion.
  - Les Secrets ne sont jamais gérés par Argo CD (ADR-002). `make secrets` les crée depuis `.env`, avec le label `app.kubernetes.io/managed-by=make-secrets`. Les namespaces qui les portent sont annotés `Prune=false,Delete=false`.
- **Conséquences** : `make up` reconstruit tout depuis Git, et une dérive est corrigée automatiquement (`selfHeal`). Argo CD lui-même n'est pas autogéré : ses mises à jour passent par `make platform`.

## ADR-025 — Exposition : Traefik et Gateway API, NodePort mappé par Kind, CA locale cert-manager

- **Statut** : accepté (phase 6)
- **Contexte** : ingress-nginx est exclu. Kind n'a pas de LoadBalancer, et les navigateurs doivent obtenir un HTTPS valide sur `*.localhost`.
- **Décision** :
  - Traefik 3.8 (chart officiel 43.3.0) sert de contrôleur **Gateway API** v1.7.0 (canal standard). Ses ports `web` et `websecure` sont des NodePort 30080 et 30443, que Kind publie sur `127.0.0.1:80` et `127.0.0.1:443`. Le port 80 redirige vers HTTPS.
  - La Gateway `web` (namespace `traefik`) n'accepte que les routes des namespaces portant le label `petite-maison.fr/gateway-access: "true"`.
  - cert-manager crée une CA autosignée (`ClusterIssuer local-ca`), qui émet un certificat pour `shop`, `auth`, `argocd` et `grafana.localhost`. Les noms sont explicites : un joker directement sous `localhost` est refusé par les navigateurs.
  - `make local-ca` exporte la CA pour l'ajouter au trousseau macOS.
- **Conséquences** : aucune entrée `/etc/hosts` n'est nécessaire, car `*.localhost` résout vers 127.0.0.1. Un nouveau nom d'hôte exige de l'ajouter au certificat.

## ADR-026 — Données et opérateurs sur Kubernetes, dans le budget de 16 Go

- **Statut** : accepté (phase 6)
- **Décision** :
  - **Kafka** : Strimzi 1.4.0 (API `kafka.strimzi.io/v1`, KRaft). Un seul `KafkaNodePool` joue les deux rôles (contrôleur et broker), avec un heap de 512 Mo. Les topics sont déclarés en `KafkaTopic`, identiques à ceux de Compose. Les métriques passent par le *Strimzi Metrics Reporter* et Kafka Exporter (lag).
  - **PostgreSQL** : CloudNativePG 1.31.0, une instance par base (`catalog-db`, `keycloak-db`). L'image est fixée à `postgresql:18.7-minimal-trixie`, la même majeure que Compose, alors que l'opérateur utiliserait PostgreSQL 19 par défaut.
  - **Keycloak** : opérateur 26.8.3, installé depuis les manifests officiels (il n'existe pas de chart officiel). Le realm est importé par `KeycloakRealmImport`, généré depuis le realm de Compose (`make realm-import`). Les placeholders sont lus dans le Secret `keycloak-realm`.
  - **Valkey** : chart officiel `valkey-io` (pas Bitnami). Le mot de passe vient d'un Secret existant.
  - **Observabilité** : kube-prometheus-stack, Loki en mode SingleBinary (rétention 48 h) et Alloy pour la collecte des logs.
  - **Kyverno** : une réplique par contrôleur. Les politiques arriveront en phase 7.
  - Toutes les charges ont des requests et des limits. Docker Desktop est limité à 10 Go et 6 CPU. Mesure au repos (`kubectl top nodes`) : environ 8,2 Go et 1 CPU pour tout le cluster.
- **Conséquences** : pas de haute disponibilité, ce qui est assumé pour un poste de développement. Les stockages sont des PVC `standard` de Kind, perdus à chaque `make down`.

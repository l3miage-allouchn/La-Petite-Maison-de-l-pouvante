# Kubernetes local (partie B)

Cluster Kind (1 control plane + 2 workers) et plateforme installée par Argo CD depuis ce dépôt.
Choix détaillés : ADR-024 à ADR-026 dans [DECISIONS.md](DECISIONS.md).

## Prérequis

| Outil | Version testée | Installation |
|---|---|---|
| Docker Desktop | 10 Go RAM, 6 CPU (Réglages → Resources) | — |
| kind | 0.33.0 | `brew install kind` |
| kubectl | 1.38 | `brew install kubectl` |
| helm | 4.3 | `brew install helm` |
| envsubst | — | `brew install gettext` |

Désactiver le Kubernetes intégré à Docker Desktop (Réglages → Kubernetes) : il consomme du CPU et
de la mémoire en permanence, il occupe les ports 80/443 (son Traefik), et Kind le remplace.
Mesure au repos : environ 8,2 Go et 1 CPU pour le cluster complet (`kubectl top nodes`).

## Démarrage

```bash
make env                                   # .env, si absent
make up                                    # cluster + secrets + Argo CD + app racine
make up GITOPS_REVISION=ma-branche         # tester une branche poussée avant la fusion
make platform-status                       # Applications Argo CD : vague, sync, santé
```

La première synchronisation complète prend 10 à 15 minutes (téléchargement des images).

## Faire confiance à la CA locale

cert-manager crée une CA propre au cluster. On l'approuve une fois par cluster :

```bash
make local-ca
sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain .local-ca.crt
```

Firefox utilise son propre magasin : Réglages → Certificats → Importer `.local-ca.crt`.

## URLs

| Service | URL | Identifiants |
|---|---|---|
| Argo CD | https://argocd.localhost | `admin` / `kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' \| base64 -d` |
| Grafana | https://grafana.localhost | `admin` / `GRAFANA_ADMIN_PASSWORD` du `.env` |
| Keycloak | https://auth.localhost | `KC_BOOTSTRAP_ADMIN_*` du `.env` |
| Boutique | https://shop.localhost | phase 7 |

## Secrets

`make secrets` crée ou met à jour (sans jamais rien commiter) :

| Namespace | Secret | Contenu |
|---|---|---|
| petite-maison | `catalog-db-app` | propriétaire de la base catalogue (basic-auth) |
| petite-maison | `valkey-users` | mot de passe de l'utilisateur ACL `default` |
| keycloak | `keycloak-db-app` | propriétaire de la base Keycloak (basic-auth) |
| keycloak | `keycloak-bootstrap-admin` | administrateur initial |
| keycloak | `keycloak-realm` | placeholders du realm (secret client, mots de passe de test, URL frontend) |
| monitoring | `grafana-admin` | administrateur Grafana |

Après une modification du `.env` : `make secrets`, puis redémarrer le composant concerné.

## Arborescence GitOps

```
gitops/
├── bootstrap/            # installé par make platform
│   ├── argocd-values.yaml
│   └── root.yaml         # Application racine (app of apps)
└── platform/
    ├── apps/             # chart Helm : une Application Argo CD par composant
    ├── values/           # valeurs des charts tiers
    └── config/           # kustomizations propres au projet (CA, Gateway, Kafka, bases, Keycloak, routes)
```

## Diagnostic

```bash
kubectl get applications -n argocd
kubectl describe application <nom> -n argocd      # erreurs de synchronisation
kubectl get gateway,httproute -A
kubectl get kafka,kafkanodepool,kafkatopic -n kafka
kubectl get clusters.postgresql.cnpg.io -A
kubectl get keycloak,keycloakrealmimport -n keycloak
kubectl top nodes
```

`make down` supprime le cluster et toutes ses données.

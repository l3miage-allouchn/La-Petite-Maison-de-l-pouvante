# Intégration continue (GitHub Actions)

## Vue d'ensemble

| Workflow | Déclenchement | Rôle |
|---|---|---|
| `ci-catalog-service.yml`, `ci-reco-service.yml`, `ci-frontend.yml` | push sur `main`, pull request, manuel | Pipeline complet d'un service |
| `e2e.yml` | idem | Stack Compose complète dans le runner → Playwright + axe → scan OWASP ZAP |
| `_security.yml` (réutilisable) | appelé par chaque service | Gitleaks + Trivy fs |
| `_container.yml` (réutilisable) | appelé par chaque service | Build, scan, SBOM, push, signature |

Chaque workflow ne travaille que si ses fichiers ont changé (`services/<svc>/**`, son workflow,
les workflows réutilisables). Le filtre est fait **au niveau des jobs** (action locale
`.github/actions/changed`) et non par `on.paths` : un job sauté rend quand même un statut, ce qui permet
d'exiger les jobs `gate-*` dans la protection de `main` sans bloquer une PR qui ne touche pas ce service.

### Étapes d'un service (dans l'ordre)

```
changes ─► quality ─────────────────────────┐
           1. lint                           │
           2. tests unitaires + couverture   ├─► container (_container.yml)
           3. tests d'intégration            │   6. build Buildx (cache GHA), runner natif par plateforme
              (Testcontainers)               │   7. scan Trivy de l'image (échec : HIGH/CRITICAL corrigeables)
           4. SonarQube Cloud (quality gate) │   8. SBOM CycloneDX → artefact
       ─► security (_security.yml)          ─┘   ── main uniquement ──
           5. Gitleaks + Trivy fs                9. push GHCR (tag = SHA court), manifeste amd64 + arm64
              (dépendances, Dockerfile,         10. signature Cosign keyless + attestation du SBOM
               secrets, fichiers compose)
                                              ─► gate-<svc> (check requis)
```

| Service | Lint | Unitaires | Intégration |
|---|---|---|---|
| catalog-service | `javac -Xlint:all` (warnings = erreurs) | `mvnw test` | `mvnw verify` (failsafe, Testcontainers) + JaCoCo ≥ 70 % |
| reco-service | ruff + mypy strict | `pytest tests/unit` | `pytest tests/integration` (Testcontainers), couverture cumulée ≥ 70 % |
| frontend | ESLint + `tsc` | Vitest + couverture ≥ 70 % | — (couvert par `e2e.yml` sur la vraie stack) |

### Sécurité de la chaîne elle-même

- Toutes les actions sont épinglées par **SHA de commit complet** (version en commentaire).
  `trivy-action` est en **v0.36.0** (release immuable, postérieure à la compromission de mars 2026,
  CVE-2026-33634) et installe Trivy via `setup-trivy` épinglé sur le commit sain `3fb12ec` (v0.2.6) ;
  binaire Trivy fixé à v0.77.0.
- `permissions: {}` au niveau du workflow, puis le minimum par job : `packages: write` et
  `id-token: write` uniquement pour les jobs qui poussent et signent.
- `persist-credentials: false` sur tous les checkouts ; aucune expression `${{ }}` interpolée dans du
  shell (passage par variables d'environnement).
- Dependabot avec un **délai de 7 jours** (`cooldown`) avant de proposer une nouvelle version.
- Vérification locale : `make lint-ci` (actionlint + zizmor).

## Configurer SonarQube Cloud (à faire une fois)

1. Aller sur <https://sonarcloud.io> → **Log in with GitHub**.
2. **+ → Create new organization → Import from GitHub** : choisir le compte `l3miage-allouchn`,
   autoriser l'application SonarQube Cloud **sur ce seul dépôt**, plan **Free** (dépôt public).
   La clé d'organisation doit être `l3miage-allouchn` (sinon, adapter `sonar.organization` dans
   `services/catalog-service/pom.xml` et les deux `sonar-project.properties`).
3. **+ → Analyze new project** → cocher le dépôt → **Set up** → choisir *Monorepo* et créer **trois
   projets** avec exactement ces clés :

   | Projet | Clé |
   |---|---|
   | catalog-service | `l3miage-allouchn_pme-catalog-service` |
   | reco-service | `l3miage-allouchn_pme-reco-service` |
   | frontend | `l3miage-allouchn_pme-frontend` |

4. Dans chaque projet : **Administration → Analysis Method → désactiver « Automatic Analysis »**
   (l'analyse vient de la CI ; les deux en même temps font échouer la CI).
5. Dans chaque projet : **Administration → New Code → « Previous version »** (recommandé pour un
   premier import ; la quality gate *Sonar way* s'applique au nouveau code).
6. Créer le jeton : avatar → **My Account → Security → Generate Tokens** : nom `github-actions-pme`,
   type **Global Analysis Token** (ou *Project Analysis Token*), expiration 90 jours. Le copier.
7. L'enregistrer comme secret du dépôt **sans qu'il passe par Git ni par l'historique du shell** :

   ```bash
   gh secret set SONAR_TOKEN --repo l3miage-allouchn/La-Petite-Maison-de-l-pouvante
   # coller le jeton puis Entrée (saisie masquée)
   ```

8. Relancer les workflows : `gh workflow run ci-catalog-service.yml` (idem pour les deux autres), ou
   **Re-run jobs** sur la PR.

Sans ce secret, l'étape Sonar échoue volontairement avec `SONAR_TOKEN secret missing` : la quality gate
est **bloquante**, l'image n'est alors ni poussée ni signée.

## Protection de `main`

Ruleset de dépôt « main protection » (Settings → Rules → Rulesets) :

- pull request obligatoire (0 approbation : projet à deux, mais revue recommandée) ;
- checks requis : `gate-catalog-service`, `gate-reco-service`, `gate-frontend`, `gate-e2e` ;
- branche à jour avant fusion, pas de force-push, pas de suppression.

Conséquence : tout changement passe par une branche et une PR (`gh pr create`), qui n'est fusionnable
que lorsque les quatre gates sont vertes.

## Vérifier une image publiée

```bash
IMAGE=ghcr.io/l3miage-allouchn/catalog-service:<sha-court>
cosign verify "$IMAGE" \
  --certificate-identity-regexp '^https://github.com/l3miage-allouchn/La-Petite-Maison-de-l-pouvante/' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
cosign verify-attestation --type cyclonedx "$IMAGE" \
  --certificate-identity-regexp '^https://github.com/l3miage-allouchn/La-Petite-Maison-de-l-pouvante/' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com | jq -r .payload | base64 -d | jq '.predicate.components | length'
docker buildx imagetools inspect "$IMAGE"   # deux plateformes : linux/amd64 et linux/arm64
```

Les paquets GHCR sont créés **privés** par défaut : pour que Kind (phase 7) les tire sans identifiant,
passer chaque paquet en *Public* (GitHub → Packages → paquet → Package settings → Change visibility).

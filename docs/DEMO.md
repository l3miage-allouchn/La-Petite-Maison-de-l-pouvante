# Démonstrations

## Démo CI (phase 5)

Prérequis : `gh` connecté, dépôt à jour (`git switch main && git pull`). Chaque scénario se joue sur une
branche jetable et une pull request **qui ne sera jamais fusionnée** : la protection de `main` l'en
empêcherait de toute façon, puisque les checks requis échouent.

### 0. Le chemin nominal (≈ 15 min)

```bash
git switch -c demo/nominal
echo "<!-- démo $(date +%s) -->" >> services/reco-service/README.md
git commit -am "docs(reco): demo pipeline run" && git push -u origin demo/nominal
gh pr create --fill && gh pr checks --watch
```

À montrer dans l'onglet *Actions* :
1. `ci reco-service` : lint → tests unitaires → intégration (Testcontainers) → Sonar (quality gate)
   → Gitleaks/Trivy fs → build → scan Trivy de l'image → SBOM (artefact `sbom-reco-service`) ;
2. `ci catalog-service` et `ci frontend` : tous les jobs **sautés** (service non modifié), gate verte ;
3. `e2e` : stack complète dans le runner, Playwright, rapport ZAP (artefact `zap-report`).

Après fusion de la PR sur `main`, le même workflow pousse `ghcr.io/l3miage-allouchn/reco-service:<sha>`
(amd64 + arm64), le signe et y attache le SBOM. Vérification : voir `docs/CI.md`, « Vérifier une image ».

### 1. Un faux secret fait échouer le pipeline (≈ 5 min)

Le hook pre-commit (Gitleaks) bloque déjà le commit en local : on le contourne volontairement avec
`--no-verify` pour simuler un poste mal configuré. La CI rattrape la fuite.

```bash
git switch main && git switch -c demo/fake-secret
# Jeton au format GitHub, généré aléatoirement : il ne donne accès à rien.
printf 'GITHUB_TOKEN = "ghp_%s"\n' "$(openssl rand -hex 18)" > services/reco-service/app/leaked_config.py
git add services/reco-service/app/leaked_config.py
git commit -m "feat(reco): add config" --no-verify      # sans --no-verify : bloqué par le hook Gitleaks
git push -u origin demo/fake-secret
gh pr create --fill --title "demo: fake secret" && gh pr checks --watch
```

Résultat attendu :
- job `security / gitleaks + trivy fs` **rouge** : Gitleaks signale `github-pat` dans
  `services/reco-service/app/leaked_config.py` (rapport SARIF en artefact) ; Trivy (scanner `secret`) aussi ;
- `container` n'est pas exécuté : aucune image construite ni poussée ;
- `gate-reco-service` rouge → bouton *Merge* bloqué par la protection de `main`.

Message à faire passer : en vrai, **le secret est compromis dès le push**. Il faut le révoquer
immédiatement ; réécrire l'historique ne suffit pas.

Nettoyage :
```bash
gh pr close demo/fake-secret --delete-branch
git switch main && git branch -D demo/fake-secret
```

### 2. Une dépendance vulnérable fait échouer le pipeline (≈ 8 min)

```bash
git switch main && git switch -c demo/vulnerable-dependency
cd services/frontend
npm install --save-exact lodash@4.17.20      # CVE-2021-23337 (HIGH, corrigée en 4.17.21)
cd ../..
git commit -am "feat(frontend): add lodash" && git push -u origin demo/vulnerable-dependency
gh pr create --fill --title "demo: vulnerable dependency" && gh pr checks --watch
```

Résultat attendu :
- job `security` **rouge** : Trivy fs liste `lodash 4.17.20` dans `package-lock.json`, sévérité HIGH,
  version corrigée `4.17.21` (seules les vulnérabilités **corrigeables** font échouer : `--ignore-unfixed`) ;
- `gate-frontend` rouge, fusion bloquée.

Variante pour montrer la correction : `npm install --save-exact lodash@4.18.0`, push → le job repasse au vert.

Nettoyage :
```bash
gh pr close demo/vulnerable-dependency --delete-branch
git switch main && git branch -D demo/vulnerable-dependency
```

### Reproduire en local (sans CI)

```bash
gitleaks git -v                                              # historique complet
trivy fs --scanners vuln,secret,misconfig --severity HIGH,CRITICAL --ignore-unfixed services/frontend
make lint-ci                                                 # actionlint + zizmor sur les workflows
```

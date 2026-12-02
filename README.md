# 4KUBE – Déploiement de fleetman sur Kubernetes

## Dépôt distant

## Architecture

## Organisation du dépôt et des charts

- `src/` : code amont (k8s-fleetman, release2), pour référence, non déployé.

## Prérequis

- **gitleaks 8.30.1** : `winget install --id Gitleaks.Gitleaks --exact --version 8.30.1` (Windows) ou binaire de la release v8.30.1 (Linux/macOS).
- **Hook anti-secret** (une fois par clone) : `git config core.hooksPath .githooks`
- **Scan de tout l'historique** : `gitleaks git --log-opts="--all" --redact -v .`

## Du cluster vide à l'application déployée

## Modifier l'application

## Choix techniques

## Perte d'un nœud worker

## Preuves de fonctionnement

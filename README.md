# 4KUBE – Déploiement de fleetman sur Kubernetes

## Dépôt distant

## Architecture

## Organisation du dépôt et des charts

```text
cluster/kind-config.yaml     # cluster kind : 1 control-plane + 3 workers (v1.37.0)
charts/fleetman-lib/         # library chart commune
charts/_template-component/  # modèle à copier pour un composant
charts/fleetman-<composant>/ # un chart par composant
platform/                    # namespace, quotas, NetworkPolicies, Gateway, HTTPRoute, SealedSecret
argocd/                      # values du chart Argo CD, application racine
argocd/apps/                 # Applications enfants
scripts/lint-all.sh          # dependency update + lint + template + dry-run serveur
docs/                        # preuves de fonctionnement (captures dans docs/img/)
src/                         # code amont k8s-fleetman release2 (référence, non déployé)
.githooks/pre-commit         # hook gitleaks sur les fichiers indexés
```

### Library chart fleetman-lib

Elle factorise :

- labels `app.kubernetes.io/*`, selector stable (`name` + `instance`) ;
- pod au profil **restricted** imposé : UID 10001, seccomp, `drop ALL`, racine en lecture seule, `writableDirs` en emptyDir ;
- Deployment, StatefulSet, Service ClusterIP, ConfigMap (montée en dossier + checksum), PDB ;
- haute dispo : topologySpread (cours 9), tolérances d'éviction 30 s ;
- garde-fous : tag figé (ni `latest` ni `<A_REMPLACER>`), requests et limits, sondes, PDB inférieur au nombre de réplicas.

Utilisation dans un chart composant :

```yaml
# Chart.yaml
dependencies:
  - name: fleetman-lib
    version: 0.1.0
    repository: file://../fleetman-lib
```

```text
# templates/deployment.yaml, service.yaml, pdb.yaml (une ligne chacun)
{{ include "fleetman-lib.deployment" . }}
{{ include "fleetman-lib.service" . }}
{{ include "fleetman-lib.pdb" . }}
```

`Chart.lock` et `charts/*.tgz` ne sont pas versionnés : Argo CD lance `helm dependency build`.

Vérifier tous les charts :

```bash
./scripts/lint-all.sh
```

## Prérequis

| Outil | Version testée | Installation |
|---|---|---|
| Docker (Engine) | 29.9.3 | https://docs.docker.com/get-docker/ |
| kind | 0.33.0 | https://kind.sigs.k8s.io/docs/user/quick-start/#installation |
| kubectl | 1.36.1 (±1 version mineure du cluster 1.37) | https://kubernetes.io/docs/tasks/tools/ |
| Helm | 4.3.2 | https://helm.sh/docs/intro/install/ |
| git | 2.56.1 | https://git-scm.com/downloads |
| gitleaks | 8.30.1 | https://github.com/gitleaks/gitleaks/releases/tag/v8.30.1 |
| kubeseal | 0.41.2 (contrôleur : chart sealed-secrets 2.22.0) | https://github.com/bitnami-labs/sealed-secrets/releases/tag/v0.41.2 |

- **Architecture** : testé sur amd64 (tags 1.1.0). Sur ARM64 : remplacer les tags par 1.0.1 (web-app : 1.0.0) dans les values.yaml.
- **CPU avec AVX** (exigé par MongoDB) : `docker run --rm alpine:3.24.4 grep -o -w -m1 avx /proc/cpuinfo`
- **RAM Docker ≥ 8 Go** : `docker info --format '{{.MemTotal}}'` (Windows/WSL2 : `memory=10GB` dans `%UserProfile%\.wslconfig`).
- **Kubernetes intégré de Docker Desktop désactivé** (il crée son propre cluster kind).
- **Hook anti-secret**, une fois par clone : `git config core.hooksPath .githooks`
- **Scan de tout l'historique** : `gitleaks git --log-opts="--all" --redact -v .`

## Du cluster vide à l'application déployée

### 1. Créer le cluster

```bash
kind create cluster --config cluster/kind-config.yaml
kubectl config current-context   # attendu : kind-fleetman
kubectl get nodes -o wide        # 1 control-plane + 3 workers Ready, v1.37.0
```

Recréer : `kind delete cluster --name fleetman`, puis la commande ci-dessus.

## Modifier l'application

## Choix techniques

## Perte d'un nœud worker

## Preuves de fonctionnement

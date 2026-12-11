# 4KUBE – Déploiement de fleetman sur Kubernetes

## Dépôt distant

## Architecture

## Composants

Un chart par composant dans `charts/`, namespace `fleetman`, Services ClusterIP uniquement.

| Composant | Rôle | Port | Service |
|---|---|---|---|
| queue | Broker ActiveMQ : transporte les positions du simulator au tracker | 61616 | `fleetman-queue:61616` |
| position-simulator | Publie les positions des véhicules dans la queue | aucun | aucun |
| position-tracker | Consomme la queue, stocke les positions dans MongoDB, API REST | 8080 | `fleetman-position-tracker:8080` |
| api-gateway | API REST de la web-app, relaie vers le tracker | 8080 | `fleetman-api-gateway:8080` |
| web-app | Front Angular (nginx non-root), relaie `/api/` vers l'api-gateway | 8080 | `fleetman-web-app:8080` (cible de la Gateway) |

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
kubectl apply -f <CHEMIN_HORS_DEPOT>/sealed-secrets-key.yaml   # clé Sealed Secrets, AVANT Argo CD (voir 2.)
```

Recréer : `kind delete cluster --name fleetman`, puis la commande ci-dessus.

### 2. Secret MongoDB

- Seul le SealedSecret chiffré est versionné (`platform/secrets/mongodb-sealedsecret.yaml`). Le contrôleur Sealed Secrets (chart 2.22.0, `kube-system`) crée le Secret `fleetman-mongodb-credentials`.
- Scope strict : déchiffrable seulement sous ce nom et dans le namespace `fleetman`.
- **Clé du contrôleur** : sauvegardée **hors du dépôt** (transmise à part au correcteur, jamais dans Git, bloquée par `.gitignore`) avec `kubectl get secret -n kube-system -l sealedsecrets.bitnami.com/sealed-secrets-key -o yaml | grep -vE '^\s+(resourceVersion|uid|creationTimestamp):' > <CHEMIN_HORS_DEPOT>/sealed-secrets-key.yaml`.
- **Cluster vide** : `kubectl apply` de ce fichier juste après `kind create cluster`, avant Argo CD ; contrôle : `kubeseal --controller-namespace kube-system --fetch-cert | openssl x509 -noout -fingerprint -sha256` identique à l'ancien cluster.
- **Sans la clé** : resceller (commande ci-dessous) et pousser. Après tout rescellement, refaire la sauvegarde (le contrôleur ajoute aussi une clé tous les 30 jours).
- Changer le mot de passe : `changeUserPassword` dans MongoDB, resceller, pousser, puis `kubectl rollout restart` de `fleetman-mongodb` et du tracker. `MONGO_INITDB_*` n'est lu que sur un volume vide.

```bash
read -rsp "Mot de passe MongoDB : " MDP; echo
kubectl create secret generic fleetman-mongodb-credentials -n fleetman \
  --from-literal=username=<UTILISATEUR> --from-literal=password="$MDP" \
  --dry-run=client -o yaml \
| kubeseal --controller-namespace kube-system --format yaml > platform/secrets/mongodb-sealedsecret.yaml
unset MDP
```

## Modifier l'application

1. Changer `image.tag` dans `charts/fleetman-<composant>/values.yaml`, et `appVersion` dans son `Chart.yaml` (même valeur).
2. Vérifier : `./scripts/lint-all.sh`
3. `git commit -am "feat(<composant>): passage en <tag>"` puis `git push`
4. Argo CD détecte le commit sur `main` et synchronise : les pods sont remplacés (`kubectl rollout status deploy/fleetman-<composant> -n fleetman`).

## Choix techniques

## Perte d'un nœud worker

| Composant | Réplicas | Si son worker tombe |
|---|---|---|
| tracker, api-gateway, web-app | 2, sur 2 nœuds (`topologySpread` ScheduleAnyway) + PDB `minAvailable: 1` | l'autre réplica sert sans interruption ; remplaçant recréé ailleurs |
| queue, simulator | 1 | recréé ailleurs après la détection + 30 s (`evictionTolerationSeconds`, défaut 300 s) ; messages en mémoire perdus |
| mongodb | 1 (StatefulSet, PV `local-path`) | **indisponible jusqu'au retour du nœud** : le PV est lié au nœud, et le StatefulSet attend la confirmation de l'arrêt |

- Mesuré (arrêt de worker2) : nœud détecté en 44–65 s, web-app remplacée 30 s plus tard ; MongoDB bloqué en `Terminating` jusqu'au retour du nœud, et toute l'API (`/api/vehicles`, `/api/history`) en erreur pendant ce temps.
- Pourquoi : stockage par défaut de kind ; un replica set MongoDB (3× la RAM, keyfile, 3 PVC > quota) ou Longhorn (open-iscsi, ~1–2 Go de RAM) est hors budget sur un poste de 8 Go.
- Tester : `docker stop fleetman-worker2`, observer `kubectl get pods -n fleetman -o wide -w`, puis `docker start fleetman-worker2`. Preuves : [docs/preuves-haute-dispo.md](docs/preuves-haute-dispo.md).

## Preuves de fonctionnement

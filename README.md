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

### 3. Secret de dépôt Argo CD (repo privé, lecture seule)

- Créer un PAT GitHub **fine-grained** en lecture seule, restreint à ce dépôt : `Settings` → `Developer settings` → `Fine-grained personal access tokens` → `Generate new token`. `Repository access` : *Only select repositories* (celui du dépôt à lire). `Repository permissions` : `Contents` = **Read-only**, `Metadata` = **Read-only** uniquement. *Expiration* courte, puis copier le `github_pat_…`.
- L'injecter dans Argo CD sans le stocker en clair :

```bash
read -rsp "GitHub token : " TOKEN; echo
kubectl create secret generic argocd-repo-<NOM> -n argocd \
  --from-literal=type=git \
  --from-literal=url=https://github.com/<ORG>/<REPO>.git \
  --from-literal=username=<UTILISATEUR> --from-literal=password="$TOKEN"
kubectl label secret argocd-repo-<NOM> -n argocd argocd.argoproj.io/secret-type=repository
unset TOKEN
```

- Contrôle : `argocd --core repo list` affiche le dépôt en **`Successful`**.

## Modifier l'application

1. Changer `image.tag` dans `charts/fleetman-<composant>/values.yaml`, et `appVersion` dans son `Chart.yaml` (même valeur).
2. Vérifier : `./scripts/lint-all.sh`
3. `git commit -am "feat(<composant>): passage en <tag>"` puis `git push`
4. Argo CD détecte le commit sur `main` et synchronise : les pods sont remplacés (`kubectl rollout status deploy/fleetman-<composant> -n fleetman`).

## Accès à l'application

La Gateway (Traefik, namespace `traefik`) est l'unique point d'entrée
applicatif : elle route `/` vers la web-app et `/api/` vers l'api-gateway.
Son Service est en `type: NodePort` (les ports d'exposition sont auto-assignés
par le cluster, plage 30000–32767 — le chart 43.2.0 ignore
`service.spec.ports[].nodePort`).

- Sur un cluster exposé à un LoadBalancer, joindre directement le NodePort.
- Sur kind sous Docker Desktop (nœuds sur un sous-réseau Docker non routable
  depuis l'hôte), un port-forward est nécessaire :

```
kubectl port-forward -n traefik svc/traefik 58080:80
```

puis ouvrir `http://127.0.0.1:58080/` dans le navigateur.
Preuve : [docs/preuves-gitops.md](docs/preuves-gitops.md).

## Choix techniques

## Sécurité

- **Namespace `fleetman` en Pod Security Standards `restricted`** (enforce, warn, audit, version v1.37) : un pod root ou privilégié est refusé.
- **securityContext imposé par `fleetman-lib`**, non modifiable par les values : UID 10001 non-root, `allowPrivilegeEscalation: false`, `drop: [ALL]`, racine en lecture seule (écriture seulement dans des `emptyDir`), seccomp `RuntimeDefault`, pas de token de ServiceAccount.
- **NetworkPolicies** (`platform/networkpolicies/`) : `default-deny-all` en Ingress et Egress, plus DNS vers CoreDNS, plus un fichier par composant qui n'ouvre que ses flux (simulator/tracker → queue:61616, tracker → mongodb:27017, api-gateway → tracker:8080, web-app → api-gateway:8080, Gateway → web-app:8080).
- **Secrets** : seulement des SealedSecrets dans Git, et la clé du contrôleur est hors dépôt (section 2 ci-dessus) ; gitleaks en hook pre-commit.
- Preuves : [docs/preuves-namespace.md](docs/preuves-namespace.md), [docs/preuves-networkpolicies.md](docs/preuves-networkpolicies.md).

## Perte d'un nœud worker

| Composant | Comportement mesuré | Justification |
|---|---|---|
| web-app, api-gateway, tracker | `drain` : 1 page et 1 appel API perdus ; panne : erreurs pendant ~50 s, puis service par le réplica restant | 2 réplicas sur 2 nœuds (`topologySpread`), PDB `minAvailable: 1` ; le Service garde le pod mort jusqu'au `NotReady` du nœud |
| queue, simulator | recréés ailleurs : `drain` en ~15 s, panne en ~1 min 30 ; messages en mémoire perdus | 1 réplica ; tolérances `not-ready`/`unreachable` réduites à 30 s (300 s par défaut) |
| mongodb | **indisponible jusqu'au retour de son nœud**, toute l'API en erreur | PV `local-path` lié au nœud ; StatefulSet : jamais deux pods sur le même volume |

- Stockage : `local-path`, celui de kind, gratuit ; les données survivent mais restent sur leur nœud.
- Alternatives : replica set MongoDB (3× la RAM, keyfile, 3 PVC au-delà du quota) ou Longhorn (open-iscsi, ~1–2 Go de RAM) : hors budget sur un poste de 8 Go.
- En production : replica set MongoDB et stockage répliqué. Preuves : [docs/preuves-haute-dispo.md](docs/preuves-haute-dispo.md).

## Preuves de fonctionnement

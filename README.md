# 4KUBE – Fleetman sur Kubernetes

Dépôt : https://github.com/JujuDeFruits/4KUBE

## Architecture

```mermaid
flowchart LR
  Client["Navigateur"] --> Traefik["Traefik · Gateway API"]
  Traefik --> Web[fleetman-web-app]
  Web -->|"/api/"| Api[fleetman-api-gateway]
  Api --> Tracker[fleetman-position-tracker]
  Tracker <--> Mongo[(MongoDB · StatefulSet)]
  Sim[fleetman-position-simulator] --> Q[fleetman-queue · ActiveMQ]
  Q --> Tracker
  ArgoCD["Argo CD · app-of-apps"] -. "sync/health · 15 Applications" .-> Web
  ArgoCD -.-> Api
  ArgoCD -.-> Tracker
  ArgoCD -.-> Mongo
  ArgoCD -.-> Q
  ArgoCD -.-> Sim
```

- Fonctionnel : le simulateur publie les positions dans une queue (ActiveMQ), le tracker les stocke dans MongoDB et expose une API REST ; la web-app remonte la carte via l'api-gateway.
- Entrée applicative unique : la **Gateway API** (Traefik) route tout le trafic vers la web-app ; son nginx relaie `/api/` vers l'api-gateway (Service ClusterIP, jamais exposé). Namespace `fleetman` unique.
- Plateforme : **Argo CD en app-of-apps** (15 Applications) déploie `charts/` en GitOps avec auto-sync et self-heal.

## Composants

| Composant | Rôle | Port | Service (ClusterIP) |
|---|---|---|---|
| web-app | Front Angular (nginx non-root), relaie `/api/` vers l'api-gateway | 8080 | `fleetman-web-app:8080` (cible de l'HTTPRoute) |
| api-gateway | API REST de la web-app, relaie vers le tracker | 8080 | `fleetman-api-gateway:8080` |
| position-tracker | Consomme la queue, stocke dans MongoDB, API REST | 8080 | `fleetman-position-tracker:8080` |
| queue | Broker ActiveMQ entre simulator et tracker | 61616 | `fleetman-queue:61616` |
| position-simulator | Publie les positions des véhicules | aucun | aucun |
| mongodb | Base des positions (StatefulSet) | 27017 | `fleetman-mongodb:27017` |

## Organisation du dépôt et des charts

```text
cluster/kind-config.yaml     # cluster kind : 1 control-plane + 3 workers (v1.37.0)
charts/fleetman-lib/         # library chart : labels, securityContext, deployment/service/pdb, haute dispo
charts/_template-component/  # modele a copier pour ajouter un composant
charts/fleetman-<composant>/ # un chart par composant
platform/                    # namespace, quotas, NetworkPolicies, Gateway API, SealedSecret
argocd/                      # values du chart Argo CD + application racine (root.yaml, 15 Applications)
scripts/lint-all.sh          # dependency update + lint --strict + template + dry-run serveur
docs/                        # preuves de fonctionnement (captures dans docs/img/)
src/                         # code amont k8s-fleetman release2 (reference, non deploye)
.githooks/                   # hook pre-commit gitleaks sur les fichiers indexes
```

Chaque chart composant dépend du **library chart `fleetman-lib`** (dépendance locale `file://../fleetman-lib`, construite par Argo CD). Il factorise :

- les labels, le selector stable et le profil **restricted** du pod (UID 10001, seccomp, `drop ALL`, racine en lecture seule) ;
- les templates Deployment / StatefulSet / Service / ConfigMap / PDB ;
- la haute dispo (`topologySpread`, éviction 30 s) et des garde-fous (tag figé, requests/limits, sondes).

Vérification de tous les charts :

```bash
./scripts/lint-all.sh
```

## Prérequis

| Outil | Version testée | Installation |
|---|---|---|
| Docker (Engine) | 29.9.3 | https://docs.docker.com/get-docker/ |
| kind | 0.33.0 | https://kind.sigs.k8s.io/docs/user/quick-start/ |
| kubectl | 1.36.1 (±1 vs cluster 1.37) | https://kubernetes.io/docs/tasks/tools/ |
| Helm | 4.3.2 | https://helm.sh/docs/intro/install/ |
| git | 2.56.1 | https://git-scm.com/downloads |
| gitleaks | 8.30.1 | https://github.com/gitleaks/gitleaks/releases/tag/v8.30.1 |
| kubeseal | 0.41.2 (contrôleur : chart sealed-secrets 2.22.0) | https://github.com/bitnami-labs/sealed-secrets/releases/tag/v0.41.2 |

- Architecture testée : **amd64** (tags 1.1.0). ARM64 : tags 1.0.1 (web-app 1.0.0) dans les `values.yaml`.
- MongoDB exige **AVX** : `docker run --rm alpine:3.24.4 grep -o -w -m1 avx /proc/cpuinfo`
- **RAM Docker ≥ 8 Go** : `docker info --format '{{.MemTotal}}'` ; Windows/WSL2 : `memory=10GB` dans `.wslconfig`.
- Désactiver le **Kubernetes intégré de Docker Desktop** (sinon conflit de cluster) et brancher les hooks : `git config core.hooksPath .githooks`.

## Déploiement depuis un cluster vide

`cluster/` et `argocd/` sont déjà dans le dépôt. Six étapes :

**1. Créer le cluster**
```bash
kind create cluster --config cluster/kind-config.yaml
kubectl get nodes -o wide   # 1 control-plane + 3 workers Ready (v1.37.0)
```
Repartir de zéro : `kind delete cluster --name fleetman`.

**2. Installer Argo CD**
```bash
helm repo add argo https://argoproj.github.io/argo-helm && helm repo update argo
helm install argocd argo/argo-cd --version 10.20.9 -n argocd --create-namespace -f argocd/values.yaml
kubectl rollout status deploy/argocd-server --timeout=180s -n argocd
kubectl rollout status statefulset/argocd-application-controller --timeout=180s -n argocd
```

**3. Secret de dépôt Argo CD (repo privé, lecture seule)**
Argo CD lit le dépôt Git privé grâce à un jeton GitHub en lecture seule :
- Créez un PAT **fine-grained** restreint à ce dépôt : `Settings` → `Developer settings` → `Fine-grained personal access tokens` → `Generate new token`. `Repository access` : *Only select repositories*. `Repository permissions` : `Contents` et `Metadata` en **Read-only**. Expiration courte. Copiez le `github_pat_…`.
- Injectez-le sans le commiter dans le dépôt (conservé dans un Secret Kubernetes qu'Argo CD lit) :
```bash
read -rsp "GitHub token : " TOKEN; echo
kubectl create secret generic argocd-repo-<NOM> -n argocd \
  --from-literal=type=git \
  --from-literal=url=https://github.com/<ORG>/<REPO>.git \
  --from-literal=username=<UTILISATEUR> --from-literal=password="$TOKEN"
kubectl label secret argocd-repo-<NOM> -n argocd argocd.argoproj.io/secret-type=repository
unset TOKEN
```
Contrôle : `argocd --core repo list` affiche le dépôt en **Successful**.

**4. Restaurer la clé du contrôleur Sealed Secrets** (avant l'étape 5, sinon la racine génère une nouvelle clé)
La clé vit **hors du dépôt** (bloquée par `.gitignore`). Sauvegarde :
```bash
kubectl get secret -n kube-system -l sealedsecrets.bitnami.com/sealed-secrets-key -o yaml \
  | grep -vE '^\s+(resourceVersion|uid|creationTimestamp):' > <CHEMIN_HORS_DEPOT>/sealed-secrets-key.yaml
```
Restauration + vérification de l'empreinte du certificat :
```bash
kubectl apply -f <CHEMIN_HORS_DEPOT>/sealed-secrets-key.yaml
kubeseal --controller-namespace kube-system --fetch-cert | openssl x509 -noout -fingerprint -sha256
```
Sans la clé : **resceler** puis pousser. Changer le mot de passe MongoDB : `changeUserPassword`, resceler, pousser, puis `kubectl rollout restart` de `fleetman-mongodb` et du tracker.
```bash
read -rsp "Mot de passe MongoDB : " MDP; echo
kubectl create secret generic fleetman-mongodb-credentials -n fleetman \
  --from-literal=username=<UTILISATEUR> --from-literal=password="$MDP" \
  --dry-run=client -o yaml \
  | kubeseal --controller-namespace kube-system --format yaml > platform/secrets/mongodb-sealedsecret.yaml
unset MDP
```

**5. Déployer l'app-of-apps**
```bash
kubectl apply -f argocd/root.yaml
kubectl -n argocd get applications   # attendu : 15/15 Synced + Healthy
```
Le warning `finalizer` est bénin. Premier boot lent (images ~160 Mo, `Progressing` quelques minutes).

**6. Accéder à l'application**
```bash
kubectl port-forward -n traefik svc/traefik 58080:80
```
Ouvrez `http://127.0.0.1:58080/` (port-forward requis : sous Docker Desktop les nœuds ne sont pas routables depuis l'hôte ; variante LoadBalancer sinon).

## Modifier l'application

1. `image.tag` dans `charts/fleetman-<composant>/values.yaml` **et** `appVersion` dans son `Chart.yaml` (même valeur).
2. Vérifier : `./scripts/lint-all.sh`
3. `git commit -am "feat(<composant>): passage en <tag>"` puis `git push`.
4. Argo CD détecte le commit et remplace les pods : `kubectl rollout status deploy/fleetman-<composant> -n fleetman`.

## Choix techniques

| Choix | Justification |
|---|---|
| kind (Docker) | cluster local fidèle, 4 nœuds, gratuit sur un poste limité |
| Gateway API + Traefik | standard émergent, une seule entrée applicative, HTTPRoute |
| Argo CD app-of-apps | GitOps déclaratif, auto-sync, self-heal, convergence 15/15 |
| Un chart Helm par composant | rendu homogène via le library chart `fleetman-lib` |
| Sealed Secrets (clé hors dépôt) | secrets chiffrés versionnés sans infra de gestion |
| MongoDB StatefulSet + local-path | persistance des positions, stockage gratuit de kind |
| 2 réplicas + `topologySpread` + PDB | haute dispo pendant drain ou panne d'un worker |
| NetworkPolicies `default-deny-all` | moindre privilège entre composants |
| Pod Security `restricted` | refus des pods root ou privilégiés |

## Sécurité

- **Pod Security Standards `restricted`** sur le namespace `fleetman` (enforce/warn/audit) : un pod root ou privilégié est refusé.
- **Profil pod imposé par `fleetman-lib`** : UID 10001 non-root, `allowPrivilegeEscalation: false`, `drop: [ALL]`, racine en lecture seule, seccomp `RuntimeDefault`, pas de token de ServiceAccount.
- **NetworkPolicies** : `default-deny-all` en Ingress/Egress + DNS, puis un fichier par composant qui n'ouvre que ses flux (queue:61616, mongodb:27017, tracker:8080, api-gateway:8080, Gateway→web-app:8080).
- **Secrets** : SealedSecrets dans Git (clé du contrôleur hors dépôt), gitleaks en hook pre-commit, mots de passe et tokens lus en interactif.

## Perte d'un nœud worker

| Composant | Comportement mesuré | Justification |
|---|---|---|
| web-app, api-gateway, tracker | drain : 1 page + 1 appel perdus ; panne : ~50 s d'erreurs puis service par le réplica restant | 2 réplicas sur 2 nœuds (`topologySpread`), PDB `minAvailable: 1` |
| queue, simulator | recréés ailleurs (drain ~15 s, panne ~1 min 30) ; messages non consommés perdus (KahaDB en emptyDir) | 1 réplica, tolérances d'éviction réduites à 30 s |
| mongodb | **indisponible jusqu'au retour de son nœud**, toute l'API en erreur | PV `local-path` lié au nœud, StatefulSet mono-vol |

Stockage : `local-path` de kind, gratuit ; les données survivent mais restent sur leur nœud. Alternatives hors budget en 8 Go de RAM : replica set MongoDB ou Longhorn. En production : replica set + stockage répliqué.

## Preuves

Cahier des charges vérifié : [docs/preuves.md](docs/preuves.md) (captures dans `docs/img/`, pages par sujet).

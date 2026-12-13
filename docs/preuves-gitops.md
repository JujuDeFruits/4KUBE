# Preuve GitOps : convergence de l'app-of-apps et accès via la Gateway

Sorties réelles relevées sur le cluster kind `fleetman` après le déploiement
complet (étape 40 : accès à l'application depuis la Gateway).

## 1. Convergence Argo CD (app-of-apps)

L'application racine `root` lit `argocd/apps` sur `origin/main`
(`targetRevision: main`, sync automatisé `prune` + `selfHeal`). Elle déclare
les 14 Applications enfants qui peuplent le cluster, dans l'ordre des vagues
(`sync-wave`) : CRDs et Sealed Secrets (vague 0), metrics-server, namespace
`fleetman` et Traefik (vague 1), secret MongoDB (vague 2), MongoDB et queue
(vague 3), api-gateway, trackers et simulateur (vague 4), web-app (vague 5),
Gateway et NetworkPolicies (vague 6).

État relevé sur `b295b7f` (HEAD de `main` au moment de la mesure), 15/15
Applications **Synced + Healthy** :

```
crds                     sync=Synced health=Healthy
fleetman-api-gateway     sync=Synced health=Healthy
fleetman-mongodb         sync=Synced health=Healthy
fleetman-position-simulator sync=Synced health=Healthy
fleetman-position-tracker   sync=Synced health=Healthy
fleetman-queue           sync=Synced health=Healthy
fleetman-web-app         sync=Synced health=Healthy
metrics-server           sync=Synced health=Healthy
mongodb-secret           sync=Synced health=Healthy
platform-gateway         sync=Synced health=Healthy
platform-namespace       sync=Synced health=Healthy
platform-networkpolicies sync=Synced health=Healthy
root                     sync=Synced health=Healthy
sealed-secrets           sync=Synced health=Healthy
traefik                  sync=Synced health=Healthy
```

Opération de sync de la racine sur `b295b7f` : **`Succeeded`**,
message `successfully synced (all tasks run)`.

## 2. Chaîne de routage Gateway

La navigation utilise l'implémentation Gateway API fournie par Traefik
(app `traefik`), avec la Gateway et la HTTPRoute dans le namespace `fleetman` :

```
Traefik (entryPoint web:8000)
  -> Gateway fleetman-gateway (class traefik, listener http:8000)
  -> HTTPRoute fleetman-web-app (match PathPrefix /, pas de hostname)
  -> Service fleetman-web-app:8080
  -> nginx (relaie /api/ vers fleetman-api-gateway:8080)
```

Points d'état vérifiés :

```
gateway.Gateway.networking.k8s.io/fleetman-gateway   class=traefik  PROGRAMMED=True
httproute.Gateway.networking.k8s.io/fleetman-web-app  (hostnames vides)
```

HTTPRoute `fleetman-web-app` : `parents=fleetman-gateway`, `Accepted=True`,
`ResolvedRefs=True`, `attachedRoutes=1`.

## 3. Test de bout en bout

Mesure intra-cluster (pod de diagnostic dans le namespace `traefik`, donc
derrière la Gateway) sur le Service `traefik` (port 80 → entryPoint `web`) :

```
GET /     -> HTTP/1.1 200 OK, Content-Length: 598, <title>Fleet Management</title>
GET /api/ -> HTTP/1.1 200 OK
```

Le front Angular est servi et la relève `/api/` atteint bien l'api-gateway
(réponse 200), ce qui valide toute la chaîne
Traefik → Gateway → web-app → api-gateway.

## 4. Accès depuis l'hôte

Le Service `traefik` est en `type: NodePort` (la Gateway est l'unique point
d'entrée applicatif). Le chart Traefik 43.2.0 ne rend pas
`service.spec.ports[].nodePort` : les ports sont donc auto-assignés par le
cluster (plage 30000–32767).

```
traefik  type=NodePort  ports: web=31406, websecure=32396
```

Sur un cluster derrière un LoadBalancer le NodePort est joignable
directement. Sur kind sous Docker Desktop, les nœuds vivent sur une sous-réseau
Docker (172.19.0.x) non routable depuis l'hôte : l'accès local passe par un
port-forward vers le Service, puis `http://127.0.0.1:<port>/` dans le
navigateur.

```
kubectl port-forward -n traefik svc/traefik 58080:80
```

L'interface « 4KUBE Fleet Management » (carte Leaflet, tableau des véhicules)
est alors accessible en local ; `GET /api/` répond 200.

## 5. Incident corrigé en route : le 504 de la Gateway

Lors des premiers tests d'accès via la Gateway, Traefik renvoyait
**HTTP 504 Gateway Timeout** après ~30 s de délai de connexion au backend
(ou 499 « Client Closed Request » si le client abandonnait avant). Cause
racine : les **NetworkPolicies du namespace `fleetman` sont appliquées** sur
ce cluster (kindnet les enforce), et `fleetman-web-app`
(`policyTypes: [Ingress, Egress]`, `ingress: []`) refusait tout ingress — y
compris depuis le namespace `traefik`.

Correction : activation de la politique `fleetman-web-app-from-gateway`
(prévue mais laissée en suspens, placeholder `<NS_GATEWAY>`), autorisant le
namespace `traefik` vers le port 8080 de la web-app. Après application,
le test ci-dessus passe en 200. Netpol vérifié :

```
ingress-from=traefik  port=8080
```

## 6. Cycle GitOps : commit, self-heal, prune, restauration (étape 41)

Démonstration du bouclage GitOps complet sur la web-app, apps avec sync
automatisé (`automated: prune: true, selfHeal: true` sur `root` et
`fleetman-web-app`), aucune intervention manuelle sur Argo CD entre les étapes.

### 6.1 Un commit déploie un changement (2 → 3 réplicas)

Commit ajoutant `replicaCount: 3` dans `charts/fleetman-web-app/values.yaml`
(+ une ConfigMap temporaire `fleetman-web-app-proof` pour la preuve de prune).
Après push et sync automatique : 3 réplicas servis, nouvelle révision inscrite.

```
# avant : b295b7f, 2/2
# après push du commit : 1d7aba9
fleetman-web-app   3/3     3            3
fleetman-web-app-proof   1     43s      # nouvelle CM déployée par le commit
```

Historique de sync d'Argo CD (révisions, dans l'ordre) :
`b295b7f → 1d7aba9` puis, plus loin, `de9c452 → 10aaa05`.

### 6.2 Self-heal : une modification manuelle est annulée

`kubectl scale deploy/fleetman-web-app --replicas=1 -n fleetman`, sans aucun
commit. Argo CD (selfHeal) recrée les réplicas voulus en ~30 s : les pods
étaient recréés (`ContainerCreating`) alors que le déploiement redevenait
`3/3` à la révision inchangée.

```
# juste après le scale : ready 1, spec déjà revenu à 3 (replicas recréés)
fleetman-web-app   1/3     3            1
fleetman-web-app-f698c4f4d-gz6xn   1/1   Running   29m   # pod restant
fleetman-web-app-f698c4f4d-g77rm   0/1   ContainerCreating  4s   # recréés
fleetman-web-app-f698c4f4d-hkmgw   0/1   Running            4s

# +30 s : état désiré restauré
fleetman-web-app   3/3     3            3
REV=1d7aba9 SYNC=Synced HEALTH=Healthy
```

### 6.3 Prune : une ressource sortie du dépôt est supprimée

Commit retirant `charts/fleetman-web-app/templates/configmap-proof.yaml` de
l'arborescence. Après sync : la ConfigMap est supprimée du cluster, le
déploiement reste intact (seule la ressource retirée est prunée).

```
# avant (CM présente)
fleetman-web-app-proof   1     3m44s
# après sync sur de9c452
configmaps "fleetman-web-app-proof" not found
fleetman-web-app   3/3     3            3     # déploiement non affecté
REV=de9c452 SYNC=Synced HEALTH=Healthy
```

### 6.4 Restauration des valeurs d'origine (3 → 2 réplicas)

Commit ramenant `replicaCount: 2`. Après sync automatique, le cluster
revient à l'état initial.

```
# après push : 10aaa05
fleetman-web-app   2/2     2            2
REV=10aaa05 SYNC=Synced HEALTH=Healthy
```

Captures (interface Argo CD) :

- [`docs/img/gitops-apps.png`](img/gitops-apps.png) : toutes les Applications
  en tuiles Synced/Healthy.
- [`docs/img/gitops-history.png`](img/gitops-history.png) : onglet
  *History and rollback* de `fleetman-web-app` montrant les 4 révisions
  `b295b7f → 1d7aba9 → de9c452 → 10aaa05` du cycle.

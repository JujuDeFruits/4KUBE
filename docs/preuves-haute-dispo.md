## Perte d'un nœud worker

Cluster kind `fleetman` (Kubernetes v1.37.0, 3 workers), sorties réelles du 11/12/2026.

### 1. Réglages

| Composant | Réplicas | Répartition | PDB | Tolérances not-ready / unreachable |
|---|---|---|---|---|
| tracker, api-gateway, web-app | 2 | `topologySpread` hostname, maxSkew 1, `ScheduleAnyway` | minAvailable 1 | 30 s |
| queue, simulator | 1 | – | – | 30 s |
| mongodb (StatefulSet, PV local-path) | 1 | – | – | 30 s |

```bash
kubectl get pods -n fleetman -o custom-columns='POD:.metadata.name,NODE:.spec.nodeName'
kubectl get pdb -n fleetman
```
```text
POD                                           NODE
fleetman-api-gateway-6dd999c869-7fmcs         fleetman-worker
fleetman-api-gateway-6dd999c869-jkbsl         fleetman-worker3
fleetman-mongodb-0                            fleetman-worker2
fleetman-position-simulator-79fb66566-p67cc   fleetman-worker3
fleetman-position-tracker-578f6d7bf-74kzv     fleetman-worker
fleetman-position-tracker-578f6d7bf-ks89c     fleetman-worker3
fleetman-queue-7fc5ffb8cd-c5mzl               fleetman-worker
fleetman-web-app-7dd5588bbf-lmpcx             fleetman-worker3
fleetman-web-app-7dd5588bbf-rk6l8             fleetman-worker2

NAME                        MIN AVAILABLE   MAX UNAVAILABLE   ALLOWED DISRUPTIONS
fleetman-api-gateway        1               N/A               1
fleetman-position-tracker   1               N/A               1
fleetman-web-app            1               N/A               1
```

Le PV de MongoDB est lié à son nœud :

```bash
kubectl get pv $(kubectl get pvc data-fleetman-mongodb-0 -n fleetman -o jsonpath='{.spec.volumeName}') \
  -o jsonpath='{.spec.storageClassName} nodeAffinity={.spec.nodeAffinity.required.nodeSelectorTerms[0].matchExpressions[0].values}'
```
```text
standard nodeAffinity=["fleetman-worker2"]
```

### 2. Test : arrêt de fleetman-worker2 (MongoDB + 1 web-app)

`docker stop fleetman-worker2`, relevé toutes les 10 s, puis `docker start fleetman-worker2`.
Sonde applicative : depuis la web-app de worker3, `wget -T 5 http://127.0.0.1:8080/api/...` (chaîne nginx -> api-gateway -> tracker -> MongoDB).

```text
t=   0s  avant  noeud=True    taints=             mongodb=Running              web-app=[worker3:Running worker2:Running]             endpoints_ready=2  /api/vehicles=200:38  /api/history=200
t=  17s  avant  noeud=True    taints=             mongodb=Running              web-app=[worker3:Running worker2:Running]             endpoints_ready=2  /api/vehicles=200:38  /api/history=200
t=32s  >>> docker stop fleetman-worker2
t=  33s  panne  noeud=True    taints=             mongodb=Running              web-app=[worker3:Running worker2:Running]             endpoints_ready=2  /api/vehicles=ERR     /api/history=ERR
t=  76s  panne  noeud=True    taints=             mongodb=Running              web-app=[worker3:Running worker2:Running]             endpoints_ready=2  /api/vehicles=ERR     /api/history=ERR
t=  97s  panne  noeud=Unknown taints=unreachable  mongodb=Running              web-app=[worker3:Running worker2:Running]             endpoints_ready=1  /api/vehicles=ERR     /api/history=ERR
t= 118s  panne  noeud=Unknown taints=unreachable  mongodb=Running/Terminating  web-app=[worker:Running worker3:Running worker2:Term] endpoints_ready=2  /api/vehicles=ERR     /api/history=ERR
...      (identique jusqu'au redémarrage)
t= 471s  panne  noeud=Unknown taints=unreachable  mongodb=Running/Terminating  web-app=[worker:Running worker3:Running worker2:Term] endpoints_ready=2  /api/vehicles=ERR     /api/history=ERR
t=495s  >>> docker start fleetman-worker2
t= 522s  retour noeud=True    taints=             mongodb=Running              web-app=[worker:Running worker3:Running]              endpoints_ready=2  /api/vehicles=ERR     /api/history=200
```

Logs du tracker pendant la panne :

```text
com.mongodb.MongoTimeoutException: Timed out after 30000 ms while waiting to connect. Client view of cluster state is {type=UNKNOWN, servers=[{address=fleetman-mongodb.fleetman.svc.cluster.local:27017
```

Après le retour (la sonde à 5 s était trop courte pour `/api/vehicles`) :

```text
mongodb-0 cree le 2026-12-11T20:37:33Z        (nouveau pod, après le retour du nœud)
vehicles: code=0 duree=17s vehicules=38
vehicles: code=0 duree=16s vehicules=38
GET / : OK 0s
```

### 3. Constats

| Étape | Mesure |
|---|---|
| Détection du nœud (`Unknown` + taint `unreachable`) | entre 44 s et 65 s après l'arrêt |
| Endpoint web-app de worker2 retiré du Service | au même relevé (t=97 s) : `endpoints_ready` 2 -> 1 |
| Remplaçant web-app `Running` sur worker | au relevé suivant (t=118 s), 30 s de tolérance après le taint |
| MongoDB | `Terminating` dès t=118 s, **jamais recréé ailleurs** (PV lié à worker2, StatefulSet en attente) |
| Retour de worker2 | nœud `Ready` et nouveau `fleetman-mongodb-0` en moins de 27 s ; `/api/history` 200 |

- Les composants sans état ont toujours gardé au moins 1 endpoint prêt (2 -> 1 -> 2).
- Mais **toute l'API dépend de MongoDB** : `/api/vehicles` et `/api/history` sont en erreur pendant toute la panne (MongoTimeoutException après 30 s), donc la carte n'affiche plus de véhicules. La page `/` n'a pas été mesurée pendant la panne (seulement après : `GET / : OK`).
- `/api/vehicles` répond en 16 à 18 s après le redémarrage de MongoDB (moins de 5 s avant le test) : le `ERR` à t=522 s vient du délai de 5 s de la sonde, pas d'une panne.
- Limite assumée : stockage local-path, MongoDB à 1 réplica (voir README, section « Perte d'un nœud worker »).

## Drain et panne brutale (étape 33)

Sorties réelles du 11/12/2026. La Gateway n'étant pas encore installée, la sonde HTTP est un pod d'un autre namespace (`gateway-test`, temporaire, fixé sur worker2) qui appelle le **Service** `fleetman-web-app`, comme le fera le proxy de la Gateway, avec la NetworkPolicy `fleetman-web-app-from-gateway` appliquée pour ce namespace. Deux boucles : la page `/` chaque seconde (délai 2 s) et `/api/vehicles/` en continu (délai 30 s, ~3–5 s par appel).

```bash
# sonde (dans le pod client)
while true; do echo "$(date -u +%H:%M:%S) page $(wget -q -O /dev/null -T 2 $U/ && echo OK || echo ERR)"; sleep 1; done &
while true; do s=$(date +%s); n=$(wget -q -O - -T 30 $U/api/vehicles/ | grep -o '"name"' | wc -l); echo "$(date -u +%H:%M:%S) api vehicules=$n duree=$(( $(date +%s)-s ))s"; done
# en parallèle, dans un autre terminal
kubectl get pods -n fleetman -o wide -w
```

### Scénario 1 : `kubectl drain` de fleetman-worker3

Avant :

```text
NAME                                         READY  STATUS   NODE
fleetman-api-gateway-6dd999c869-jkbsl        1/1    Running  fleetman-worker3
fleetman-api-gateway-6dd999c869-q77s9        1/1    Running  fleetman-worker2
fleetman-mongodb-0                           1/1    Running  fleetman-worker2
fleetman-position-simulator-79fb66566-p67cc  1/1    Running  fleetman-worker3
fleetman-position-tracker-578f6d7bf-bcvpx    1/1    Running  fleetman-worker2
fleetman-position-tracker-578f6d7bf-ks89c    1/1    Running  fleetman-worker3
fleetman-queue-7fc5ffb8cd-zrt6b              1/1    Running  fleetman-worker3
fleetman-web-app-7dd5588bbf-ldvzx            1/1    Running  fleetman-worker2
fleetman-web-app-7dd5588bbf-lmpcx            1/1    Running  fleetman-worker3
```

Pendant :

```bash
kubectl drain fleetman-worker3 --ignore-daemonsets --delete-emptydir-data
```
```text
20:46:57 >>> drain fleetman-worker3
node/fleetman-worker3 cordoned
Warning: ignoring DaemonSet-managed Pods: kube-system/kindnet-p4p65, kube-system/kube-proxy-kr2w5
evicting pod fleetman/fleetman-api-gateway-6dd999c869-jkbsl
evicting pod fleetman/fleetman-web-app-7dd5588bbf-lmpcx
evicting pod fleetman/fleetman-queue-7fc5ffb8cd-zrt6b
evicting pod fleetman/fleetman-position-simulator-79fb66566-p67cc
evicting pod fleetman/fleetman-position-tracker-578f6d7bf-ks89c
node/fleetman-worker3 drained
20:46:59 <<< drain termine (code 0)
20:47:13 tous les pods fleetman Ready

NAME                     STATUS                     ROLES           AGE   VERSION
fleetman-worker3         Ready,SchedulingDisabled   <none>          34h   v1.37.0

NAME                                         READY  STATUS   NODE
fleetman-api-gateway-6dd999c869-nqdtz        1/1    Running  fleetman-worker
fleetman-api-gateway-6dd999c869-q77s9        1/1    Running  fleetman-worker2
fleetman-mongodb-0                           1/1    Running  fleetman-worker2
fleetman-position-simulator-79fb66566-8vjvx  1/1    Running  fleetman-worker
fleetman-position-tracker-578f6d7bf-bcvpx    1/1    Running  fleetman-worker2
fleetman-position-tracker-578f6d7bf-mwlbx    1/1    Running  fleetman-worker
fleetman-queue-7fc5ffb8cd-5pb4t              1/1    Running  fleetman-worker
fleetman-web-app-7dd5588bbf-ldvzx            1/1    Running  fleetman-worker2
fleetman-web-app-7dd5588bbf-mbrmc            1/1    Running  fleetman-worker
```

Sonde : 29 pages entre 20:46:57 et 20:47:45, dont 1 en erreur ; 1 appel API perdu (délai de 30 s), puis retour normal.

```text
20:46:57 page ERR
20:46:57 api  vehicules=38 duree=4s
20:47:27 api  vehicules=0 duree=30s
20:47:32 api  vehicules=38 duree=5s
20:47:35 api  vehicules=38 duree=3s
```

Après : `kubectl uncordon fleetman-worker3`, nœud `Ready`, 9 pods `Running`.

### Scénario 2 : `docker stop fleetman-worker3` (panne brutale)

Avant : même répartition qu'au scénario 1 (worker3 porte api-gateway, simulator, tracker, queue, web-app ; MongoDB sur worker2).

Pendant :

```text
20:50:47 >>> stop fleetman-worker3
20:51:35 noeud=Ready     taints=
20:51:40 noeud=NotReady  taints=unreachable
20:52:19 <<< 9 pods Ready hors fleetman-worker3

NAME                                         READY  STATUS       NODE
fleetman-api-gateway-6dd999c869-2sfgf        1/1    Running      fleetman-worker
fleetman-api-gateway-6dd999c869-c2n2j        1/1    Terminating  fleetman-worker3
fleetman-api-gateway-6dd999c869-q77s9        1/1    Running      fleetman-worker2
fleetman-mongodb-0                           1/1    Running      fleetman-worker2
fleetman-position-simulator-79fb66566-fb44s  1/1    Terminating  fleetman-worker3
fleetman-position-simulator-79fb66566-vhmkl  1/1    Running      fleetman-worker
fleetman-position-tracker-578f6d7bf-bcvpx    1/1    Running      fleetman-worker2
fleetman-position-tracker-578f6d7bf-gcv64    1/1    Terminating  fleetman-worker3
fleetman-position-tracker-578f6d7bf-nzhhn    1/1    Running      fleetman-worker
fleetman-queue-7fc5ffb8cd-lswfd              1/1    Running      fleetman-worker
fleetman-queue-7fc5ffb8cd-sgm6t              1/1    Terminating  fleetman-worker3
fleetman-web-app-7dd5588bbf-ldvzx            1/1    Running      fleetman-worker2
fleetman-web-app-7dd5588bbf-m6xsg            1/1    Running      fleetman-worker
fleetman-web-app-7dd5588bbf-v9wtc            1/1    Terminating  fleetman-worker3
```

Sonde : 79 pages entre 20:50:47 et 20:52:20, dont 12 en erreur, toutes entre 20:50:48 et 20:51:35 ; API en erreur de 20:50:50 à 20:51:40, puis 38 véhicules.

```text
20:50:47 api  vehicules=38 duree=4s
20:50:50 api  vehicules=0 duree=3s
20:51:20 api  vehicules=0 duree=30s
20:51:34 api  vehicules=0 duree=14s
20:51:40 api  vehicules=0 duree=3s
20:51:43 api  vehicules=38 duree=3s
20:51:47 api  vehicules=38 duree=4s
```

Après : `docker start fleetman-worker3`, nœud `Ready` à 20:52:23, anciens pods supprimés, 9 pods `Running`.

### Lecture des résultats

| | Drain (planifié) | Panne brutale |
|---|---|---|
| Arrêt des pods | immédiat, par éviction respectant les PDB | aucun : le nœud ne répond plus |
| Pod mort retiré du Service | dès l'éviction | au passage `NotReady` du nœud (~50 s) |
| Erreurs côté client | 1 page, 1 appel API | 12 pages sur 29 (41 %) et toute l'API pendant ~50 s |
| Remplaçants Ready | 16 s après le début | 92 s après (détection + 30 s de tolérance + démarrage) |

- En panne brutale, le service revient **dès que le nœud est déclaré `NotReady`** (20:51:43), avant même la fin des remplaçants (20:52:19) : ce sont les réplicas restants sur les autres nœuds qui servent.
- L'API échoue plus que la page : chaque appel traverse 3 Services (web-app, api-gateway, tracker), chacun pouvant tomber sur le pod mort.

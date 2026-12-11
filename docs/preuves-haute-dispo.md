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

## NetworkPolicies : namespace fleetman isolé, flux applicatifs seuls autorisés

Cluster kind `fleetman` (Kubernetes v1.37.0, CNI kindnet `kindest/kindnetd:v20260820-69b56db7`), dossier `platform/networkpolicies/`, sorties réelles du 11/12/2026.

### 1. Flux autorisés

| Source | Destination | Port | Politique egress | Politique ingress |
|---|---|---|---|---|
| position-simulator | queue | TCP 61616 | `fleetman-position-simulator` | `fleetman-queue` |
| position-tracker | queue | TCP 61616 | `fleetman-position-tracker` | `fleetman-queue` |
| position-tracker | mongodb | TCP 27017 | `fleetman-position-tracker` | `fleetman-mongodb` |
| api-gateway | position-tracker | TCP 8080 | `fleetman-api-gateway` | `fleetman-position-tracker` |
| web-app | api-gateway | TCP 8080 | `fleetman-web-app` | `fleetman-api-gateway` |
| Pods Gateway API | web-app | TCP 8080 | – | `fleetman-web-app-from-gateway` (en attente du namespace Gateway) |
| tous les pods | CoreDNS (kube-system) | UDP/TCP 53 | `allow-dns` | – |

Tout le reste est refusé par `default-deny-all` (Ingress et Egress). Sélecteurs : `app.kubernetes.io/name` + `app.kubernetes.io/instance` (labels de `fleetman-lib`).

### 2. Le CNI applique les NetworkPolicies (avant / après)

Client : pod web-app.

| Flux | Sans politique | default-deny-all | + allow-dns |
|---|---|---|---|
| DNS interne / externe | ouvert | bloqué | ouvert |
| web-app -> api-gateway:8080 | ouvert | bloqué | bloqué |
| web-app -> mongodb:27017 | ouvert | bloqué | bloqué |
| web-app -> Internet 1.1.1.1:443 | ouvert | bloqué | bloqué |

### 3. Application

```bash
kubectl apply -k platform/networkpolicies
kubectl get networkpolicy -n fleetman
```
```text
NAME                         POD-SELECTOR
allow-dns                    <none>
default-deny-all             <none>
fleetman-api-gateway         app.kubernetes.io/instance=fleetman-api-gateway,app.kubernetes.io/name=fleetman-api-gateway
fleetman-mongodb             app.kubernetes.io/instance=fleetman-mongodb,app.kubernetes.io/name=fleetman-mongodb
fleetman-position-simulator  app.kubernetes.io/instance=fleetman-position-simulator,app.kubernetes.io/name=fleetman-position-simulator
fleetman-position-tracker    app.kubernetes.io/instance=fleetman-position-tracker,app.kubernetes.io/name=fleetman-position-tracker
fleetman-queue               app.kubernetes.io/instance=fleetman-queue,app.kubernetes.io/name=fleetman-queue
fleetman-web-app             app.kubernetes.io/instance=fleetman-web-app,app.kubernetes.io/name=fleetman-web-app
```

### 4. Matrice complète depuis les vrais pods

Chaque pod source tente une connexion TCP vers chaque Service (`bash /dev/tcp`, `nc` pour la web-app), après `kubectl rollout restart` (connexions neuves).

```bash
kubectl exec -n fleetman deploy/fleetman-position-simulator -- timeout 4 bash -c '</dev/tcp/fleetman-mongodb/27017'   # bloqué
kubectl exec -n fleetman deploy/fleetman-position-tracker  -- timeout 4 bash -c '</dev/tcp/fleetman-mongodb/27017'   # ouvert
```
```text
source \ dest       queue:61616  mongodb:27017  tracker:8080  api-gateway:8080  web-app:8080
position-simulator  OUVERT       -              -             -                 -
position-tracker    OUVERT       OUVERT         -             -                 -
api-gateway         -            -              OUVERT        -                 -
web-app             -            -              -             OUVERT            -
queue               -            -              -             -                 -
mongodb             -            -              -             -                 -
```

5 flux ouverts (exactement ceux du tableau), 25 bloqués.

### 5. Pod quelconque (debug, profil restricted) -> bloqué

```bash
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata: {name: netpol-debug, namespace: fleetman, labels: {app.kubernetes.io/name: netpol-debug}}
spec:
  automountServiceAccountToken: false
  securityContext: {runAsNonRoot: true, runAsUser: 10001, runAsGroup: 10001, seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: debug
      image: alpine:3.24.4
      command: ["sleep", "3600"]
      securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: ["ALL"]}}
      resources: {requests: {cpu: 10m, memory: 16Mi}, limits: {cpu: 100m, memory: 32Mi}}
EOF
kubectl exec -n fleetman netpol-debug -- nc -z -w 4 fleetman-mongodb 27017; echo $?
kubectl delete pod netpol-debug -n fleetman
```
```text
  DNS fleetman-mongodb       : resolu (allow-dns)
  -> fleetman-mongodb:27017 : BLOQUE
  -> fleetman-queue:61616 : BLOQUE
  -> fleetman-position-tracker:8080 : BLOQUE
  -> fleetman-api-gateway:8080 : BLOQUE
  -> fleetman-web-app:8080 : BLOQUE
```

### 6. Sondes kubelet toujours fonctionnelles

Le trafic venant du nœud (kubelet) est toujours autorisé.

```bash
kubectl get pods -n fleetman
kubectl get events -n fleetman --field-selector reason=Unhealthy
```
```text
POD                                           READY   RESTARTS   STATUS
fleetman-api-gateway-688bc7446-7mhcw          true    0          Running
fleetman-api-gateway-688bc7446-z6fph          true    0          Running
fleetman-mongodb-0                            true    1          Running
fleetman-position-simulator-79fb66566-p67cc   true    0          Running
fleetman-position-tracker-9b9f95bdb-k6bjj     true    0          Running
fleetman-position-tracker-9b9f95bdb-xb78g     true    0          Running
fleetman-queue-7fc5ffb8cd-c5mzl               true    0          Running
fleetman-web-app-c58bf4698-hmq5n              true    0          Running
fleetman-web-app-c58bf4698-ph7hn              true    0          Running
```
Aucune sonde en échec hors démarrage.

### 7. La carte s'affiche (chaîne complète web-app -> api-gateway -> tracker -> queue / MongoDB)

```bash
kubectl port-forward -n fleetman svc/fleetman-web-app 18080:8080   # puis http://localhost:18080
curl -s -o /dev/null -w '%{http_code}\n' http://localhost:18080/api/vehicles/
```
```text
GET /                            : HTTP 200  titre=<title>Fleet Management</title>
GET /api/vehicles/               : HTTP 200  vehicules=38
exemple                          : {"name":"Village Truck","lat":53.2948130,"longitude":-1.6369040,"timestamp":"2026-12-11T20:16:38.360+0000","speed":16.522181262870692}
GET /api/history/Village%20Truck : HTTP 200  points=3938
```
Le port-forward entre dans le pod web-app par le kubelet : il ne teste pas l'entrée Gateway -> web-app, qui sera prouvée avec la Gateway.

![Carte fleetman avec NetworkPolicies](img/carte-networkpolicies.png)

## Namespace fleetman : profil restricted, quota et LimitRange

Cluster kind `fleetman` (Kubernetes v1.37.0), dossier `platform/namespace/`, sorties réelles du 11/12/2026.

### 1. Application et contrôle

```bash
kubectl apply -k platform/namespace
kubectl get ns fleetman --show-labels
kubectl describe resourcequota -n fleetman
kubectl describe limitrange -n fleetman
```
```text
namespace/fleetman created
resourcequota/fleetman-quota created
limitrange/fleetman-limits created

NAME       STATUS   AGE   LABELS
fleetman   Active   0s    app.kubernetes.io/part-of=fleetman,kubernetes.io/metadata.name=fleetman,pod-security.kubernetes.io/audit-version=v1.37,pod-security.kubernetes.io/audit=restricted,pod-security.kubernetes.io/enforce-version=v1.37,pod-security.kubernetes.io/enforce=restricted,pod-security.kubernetes.io/warn-version=v1.37,pod-security.kubernetes.io/warn=restricted

Resource                Used  Hard
limits.cpu              0     12
limits.memory           0     7Gi
persistentvolumeclaims  0     2
pods                    0     15
requests.cpu            0     1500m
requests.memory         0     3584Mi
requests.storage        0     5Gi
services                0     8
services.loadbalancers  0     0
services.nodeports      0     0

Type        Resource  Min  Max  Default Request  Default Limit
Container   cpu       -    2    50m              500m
Container   memory    -    2Gi  64Mi             256Mi
```

### 2. Pod root refusé

```bash
kubectl run root-pod -n fleetman --image=nginx:1.30.8-alpine
```
```text
Error from server (Forbidden): pods "root-pod" is forbidden: violates PodSecurity "restricted:v1.37": allowPrivilegeEscalation != false (container "root-pod" must set securityContext.allowPrivilegeEscalation=false), unrestricted capabilities (container "root-pod" must set securityContext.capabilities.drop=["ALL"]), runAsNonRoot != true (pod or container "root-pod" must set securityContext.runAsNonRoot=true), seccompProfile (pod or container "root-pod" must set securityContext.seccompProfile.type to "RuntimeDefault" or "Localhost")
```

### 3. Pod privilégié refusé

```bash
kubectl run priv-pod -n fleetman --image=nginx:1.30.8-alpine --privileged
```
```text
Error from server (Forbidden): pods "priv-pod" is forbidden: violates PodSecurity "restricted:v1.37": privileged (container "priv-pod" must not set securityContext.privileged=true), allowPrivilegeEscalation != false (...), unrestricted capabilities (...), runAsNonRoot != true (...), seccompProfile (...)
```

### 4. Aucun pod existant ne viole le profil

```bash
kubectl label --dry-run=server --overwrite ns fleetman pod-security.kubernetes.io/enforce-version=latest
kubectl label --dry-run=server --overwrite ns kube-system pod-security.kubernetes.io/enforce=restricted   # témoin
```
```text
namespace/fleetman labeled (server dry run)

namespace/kube-system labeled (server dry run)
Warning: existing pods in namespace "kube-system" violate the new PodSecurity enforce level "restricted:latest"
Warning: kube-proxy-9s2f4 (and 3 other pods): host namespaces, privileged, allowPrivilegeEscalation != false, ...
```

- `fleetman` : aucun avertissement. On change `enforce-version` pour forcer la réévaluation : avec la même valeur, kubectl répond `not labeled`.
- `kube-system` (témoin) : les pods système, privilégiés, sont signalés. La vérification fonctionne donc.
- Les 6 charts passent aussi `scripts/lint-all.sh`, qui fait un dry-run serveur dans `fleetman` et échoue sur tout avertissement PodSecurity.

### 5. Dépassement du quota refusé

Pod conforme au profil restricted, avec 4 conteneurs de 2Gi de limite mémoire chacun, soit 8Gi pour un quota de 7Gi :

```bash
kubectl apply -f quota-pod.yaml
```
```text
Error from server (Forbidden): error when creating "quota-pod.yaml": pods "quota-pod" is forbidden: exceeded quota: fleetman-quota, requested: limits.memory=8Gi, used: limits.memory=0, limited: limits.memory=7Gi
```

Témoin : le même pod à 1Gi par conteneur (4Gi) est accepté (`pod/quota-pod created (server dry run)`).

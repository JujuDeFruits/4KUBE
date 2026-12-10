## Persistance MongoDB : les données survivent à la suppression du pod

Cluster kind `fleetman`, chart `fleetman-mongodb` (mongo:8.0.40), sorties réelles du 10/12/2026.
Le mot de passe n'apparaît nulle part : `mongosh` le lit dans les variables du pod, alimentées par le Secret (`secretKeyRef`).

Requête de comptage, réutilisée avant et après :

```powershell
$q = "db.getSiblingDB('admin').auth(process.env.MONGO_INITDB_ROOT_USERNAME, process.env.MONGO_INITDB_ROOT_PASSWORD); const c = db.getSiblingDB('fleetman').vehiclePosition; print('positions=' + c.countDocuments()); print('plus_ancienne=' + c.find().sort({_id:1}).limit(1).next()._id)"
```

### 1. Avant

```powershell
kubectl -n fleetman get pod fleetman-mongodb-0 -o custom-columns=POD_UID:.metadata.uid,CREE:.metadata.creationTimestamp
kubectl -n fleetman exec fleetman-mongodb-0 -- mongosh --quiet --norc --eval $q
```
```text
POD_UID                                CREE
3da9e4af-b34d-4072-bb04-3637b196eb36   2026-12-10T10:24:33Z
positions=189
plus_ancienne=6b1a7e771df9bf0b5d0e67b2
```

### 2. Suppression du pod

```powershell
kubectl -n fleetman delete pod fleetman-mongodb-0
kubectl -n fleetman wait --for=create pod/fleetman-mongodb-0 --timeout=60s
kubectl -n fleetman wait --for=condition=Ready pod/fleetman-mongodb-0 --timeout=300s
```
```text
pod "fleetman-mongodb-0" deleted from fleetman namespace
pod/fleetman-mongodb-0 condition met
pod/fleetman-mongodb-0 condition met
```

### 3. Après

```text
POD_UID                                CREE
596ee129-7aeb-49d5-acea-cecbbd3c7170   2026-12-10T10:27:36Z
positions=281
plus_ancienne=6b1a7e771df9bf0b5d0e67b2
```

- Nouveau pod (UID et date différents).
- Même plus ancien document : l'historique est intact.
- Le compteur a augmenté, car le simulateur continue d'écrire pendant le test.

### 4. PVC, PV et StorageClass

```powershell
kubectl -n fleetman get pvc
kubectl get pv            # objet de cluster, sans namespace
kubectl get storageclass
```
```text
NAME                      STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS
data-fleetman-mongodb-0   Bound    pvc-2c0f9c75-80d0-4bdb-9b8d-1ae1c34cc7be   2Gi        RWO            standard

NAME                                       CAPACITY   ACCESS MODES   RECLAIM POLICY   STATUS   CLAIM                              STORAGECLASS
pvc-2c0f9c75-80d0-4bdb-9b8d-1ae1c34cc7be   2Gi        RWO            Delete           Bound    fleetman/data-fleetman-mongodb-0   standard

NAME                 PROVISIONER             RECLAIMPOLICY   VOLUMEBINDINGMODE      ALLOWVOLUMEEXPANSION
standard (default)   rancher.io/local-path   Delete          WaitForFirstConsumer   false
```

- **PVC** `data-fleetman-mongodb-0` : demande de 2Gi, créée par le `volumeClaimTemplates` du StatefulSet, montée sur `/data/db`.
- **PV** `pvc-2c0f…` : volume réel, créé automatiquement par le provisionneur de la **StorageClass** `standard` (local-path), lié au PVC (`Bound`).
- Supprimer le pod ne touche ni au PVC ni au PV : le nouveau pod `fleetman-mongodb-0` remonte le même PVC.
- `RECLAIM POLICY: Delete` : c'est la suppression du **PVC** qui effacerait les données, pas celle du pod.

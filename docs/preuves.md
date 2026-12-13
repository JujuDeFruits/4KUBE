# Preuves de fonctionnement de 4KUBE

Plateforme Fleetman déployée sur un cluster kind `fleetman` (Kubernetes
v1.37.0, 4 nœuds) et pilotée par Argo CD en app-of-apps (15 Applications).
Sauf mention contraire, sorties réelles relevées sur le cluster le
13/12/2026. Chaque critère du cahier des charges est accompagné de la commande, d'une
sortie courte **ou** d'une capture dans `docs/img/`, et renvoie à la page
détaillée du sujet concerné.

## 1. État de la plateforme

```bash
kubectl get nodes -o wide
kubectl get pods -n fleetman -o wide
```

```text
NAME                     STATUS   ROLES           AGE   VERSION   INTERNAL-IP   OS-IMAGE
fleetman-control-plane   Ready    control-plane   10h   v1.37.0   172.19.0.5    Debian GNU/Linux 13 (trixie)
fleetman-worker          Ready    <none>          10h   v1.37.0   172.19.0.8    Debian GNU/Linux 13 (trixie)
fleetman-worker2         Ready    <none>          10h   v1.37.0   172.19.0.6    Debian GNU/Linux 13 (trixie)
fleetman-worker3         Ready    <none>          10h   v1.37.0   172.19.0.7    Debian GNU/Linux 13 (trixie)

NAME                                           READY   STATUS    RESTARTS   AGE   NODE
fleetman-api-gateway-7b9984db8f-fqnkv          1/1     Running   0          10h   fleetman-worker3
fleetman-api-gateway-7b9984db8f-xlvx6          1/1     Running   0          10h   fleetman-worker
fleetman-mongodb-0                             1/1     Running   3          10h   fleetman-worker2
fleetman-position-simulator-7fbf797c88-pxl7s   1/1     Running   0          10h   fleetman-worker3
fleetman-position-tracker-6c74877c67-n596z     1/1     Running   0          10h   fleetman-worker
fleetman-position-tracker-6c74877c67-wsbzw     1/1     Running   0          10h   fleetman-worker2
fleetman-queue-f845c69d8-m7897                 1/1     Running   0          10h   fleetman-worker
fleetman-web-app-f698c4f4d-gz6xn               1/1     Running   0          10h   fleetman-worker3
fleetman-web-app-f698c4f4d-hkmgw               1/1     Running   0          9h    fleetman-worker2
```

## 2. Convergence GitOps : toutes les Applications Synced et Healthy

```bash
kubectl -n argocd get application
```

15/15 Applications en **Synced + Healthy** (root + 14 enfants, dont
`fleetman-web-app`, `traefik`, `mongodb-secret`, `sealed-secrets`, les
apps `platform-*` et les charts Fleetman).

![Applications Argo CD Synced/Healthy](img/gitops-apps.png)

Détail : [preuves-gitops.md](preuves-gitops.md#1-convergence-argo-cd-app-of-apps).

## 3. Application dans le navigateur via la Gateway

L'accès local passe par un port-forward vers le Service `traefik` (les nœuds
kind ne sont pas routables depuis l'hôte Windows) ; la requête traverse bien
la Gateway : `Traefik → Gateway fleetman-gateway → HTTPRoute → web-app`.

```bash
kubectl port-forward -n traefik svc/traefik 58080:80
# http://127.0.0.1:58080/  ->  interface « 4KUBE Fleet Management »
```

![Application Fleet Management via la Gateway](img/app-gateway.png)

Détail : [preuves-gitops.md](preuves-gitops.md#2-chaîne-de-routage-gateway).

## 4. Cycle GitOps : un commit déploie un changement, une modification manuelle est corrigée (étape 41)

Sans aucune intervention manuelle sur Argo CD (sync automatisé `prune` +
`selfHeal` sur `root` et `fleetman-web-app`) :

| Étape | Ce qui est prouvé | Résultat |
|---|---|---|
| Commit `replicaCount: 2 → 3` | un commit déploie un changement | 3/3 réplicas servis, révision `1d7aba9` |
| `kubectl scale --replicas=1` | self-heal : modification manuelle corrigée | 3/3 restauré en ~30 s, révision inchangée |
| Commit retirant une ressource | prune : ressource sortie du dépôt supprimée | nouvelle CM absente du cluster |
| Commit `replicaCount: 3 → 2` | retour à l'état d'origine | 2/2, Synced + Healthy (`10aaa05`) |

Historique de sync des 4 révisions :
`b295b7f → 1d7aba9 → de9c452 → 10aaa05`.

![Historique de sync Argo CD](img/gitops-history.png)

Détail : [preuves-gitops.md](preuves-gitops.md#6-cycle-gitops--commit-self-heal-prune-restauration-étape-41).

## 5. Disponibilité pendant le drain / l'arrêt d'un worker (étape 33)

Sonde HTTP depuis un pod client, pendant l'arrêt réel d'un worker :

- **Drain planifié** de `fleetman-worker3` : 1 page en erreur sur 29,
  1 appel API perdu, tous les remplaçants Ready en ~16 s.
- **Panne brutale** (`docker stop` du worker) : API indisponible ~50 s (temps
  de détection du nœud `NotReady`), puis les **réplicas restants** des autres
  nœuds servent ; remplaçants Ready en ~92 s. Les composants sans état
  gardent toujours au moins un réplica prêt (PDB `minAvailable: 1`).

Détail : [preuves-haute-dispo.md](preuves-haute-dispo.md).

## 6. Persistance MongoDB

Pod du StatefulSet supprimé, puis recréé : **le plus ancien document est
intact** (même `_id`), le pod a un nouvel UID. Les données sont portées par
le PVC `data-fleetman-mongodb-0` lié au PV de la StorageClass `standard`
(local-path) ; la suppression du pod ne touche ni PVC ni PV.

Détail : [preuves-mongodb.md](preuves-mongodb.md).

## 7. Sécurité : refus d'un Pod privilégié

Namespace `fleetman` en PodSecurity `restricted`. Tout pod privilégié ou
root est rejeté par l'admission :

```bash
kubectl run priv-pod -n fleetman --image=nginx:1.30.8-alpine --privileged
```

```text
Error from server (Forbidden): pods "priv-pod" is forbidden: violates
PodSecurity "restricted:v1.37": privileged (container "priv-pod" must not set
securityContext.privileged=true), allowPrivilegeEscalation != false (...),
unrestricted capabilities (...), runAsNonRoot != true (...), seccompProfile (...)
```

Le pod `root-pod` (non privilégié mais root) et tout dépassement du quota /
`LimitRange` sont refusés de la même façon.

Détail : [preuves-namespace.md](preuves-namespace.md).

## 8. Segmentation réseau : flux bloqué par NetworkPolicy

kindnet applique les NetworkPolicies. Depuis un pod `netpol-debug` (profil
restricted) non couvert par une politique ingress, toutes les connexions aux
Services applicatifs sont **BLOQUÉES** (seul l'egress DNS est autorisé) :

```text
  DNS fleetman-mongodb       : resolu (allow-dns)
  -> fleetman-mongodb:27017 : BLOQUE
  -> fleetman-queue:61616   : BLOQUE
  -> fleetman-position-tracker:8080 : BLOQUE
  -> fleetman-api-gateway:8080 : BLOQUE
  -> fleetman-web-app:8080  : BLOQUE
```

Seuls les flux du besoin métier sont ouverts (simulateur/tracker → queue,
tracker → MongoDB, api-gateway → tracker, web-app → api-gateway, Gateway →
web-app), soit 5 flux ouverts et 25 bloqués.

![Carte Fleetman avec NetworkPolicies](img/carte-networkpolicies.png)

Détail : [preuves-networkpolicies.md](preuves-networkpolicies.md).

## 9. `helm lint` sans erreur

Les 6 charts composants sont validés par le projet via
`scripts/lint-all.sh` (appVersion = image.tag, `helm dependency update`,
`helm lint --strict`, `helm template`, dry-run serveur). Le lint lui-même,
cœur de la preuve, passe sur chacun :

```text
fleetman-api-gateway          1 chart(s) linted, 0 chart(s) failed
fleetman-mongodb              1 chart(s) linted, 0 chart(s) failed
fleetman-position-simulator   1 chart(s) linted, 0 chart(s) failed
fleetman-position-tracker     1 chart(s) linted, 0 chart(s) failed
fleetman-queue                1 chart(s) linted, 0 chart(s) failed
fleetman-web-app              1 chart(s) linted, 0 chart(s) failed
```

⚠ `scripts/lint-all.sh` applique ensuite un dry-run serveur `--server-side`
**sans `--force-conflicts`** : sur un cluster GitOps live, l'étape rapporte
un conflit de field-managers avec `argocd-controller` pour les ressources déjà
gérées par Argo CD (ex. le `volumeClaimTemplates` de MongoDB). Ce n'est pas
une erreur de lint et ne bloque pas le déploiement : le « helm lint sans
erreur » est attesté par les « 0 chart(s) failed » ci-dessus.

## 10. Contrôle des secrets

Un scan des pages (`password`, `mot de passe`, `token`, PAT, clés) ne
retrouve aucun secret : la seule occurrence du mot « password » est un
placeholder d'environnement (`process.env.MONGO_INITDB_ROOT_PASSWORD`,
jamais sa valeur) dans `preuves-mongodb.md`. Les captures montrent
uniquement l'UI Fleet Management et l'UI Argo CD, sans champ de mot de passe.

## Tableau récapitulatif : critère du cahier des charges

| Critère du cahier des charges | Preuve | Lien |
|---|---|---|
| État de la plateforme (`kubectl get nodes/pods -o wide`) | sorties réelles, section 1 | – |
| Toutes les Applications Argo CD Synced et Healthy | capture `gitops-apps.png` + 15/15 | preuves-gitops.md §1 |
| Application dans le navigateur via la Gateway | capture `app-gateway.png` | preuves-gitops.md §2-4 |
| Un commit déploie un changement + modification manuelle corrigée (étape 41) | sorties + capture `gitops-history.png` | preuves-gitops.md §6 |
| Application disponible pendant drain / arrêt d'un worker (étape 33) | sondes (1/[29] drain, ~50 s panne) | preuves-haute-dispo.md |
| Persistance MongoDB | plus ancien document conservé, nouveau pod | preuves-mongodb.md |
| Refus d'un Pod privilégié | sortie `Forbidden` (PodSecurity restricted) | preuves-namespace.md |
| Flux bloqué par NetworkPolicy | matrice `BLOQUE` (5 ouverts / 25 bloqués) | preuves-networkpolicies.md |
| `helm lint` sans erreur | `0 chart(s) failed` sur les 6 charts | scripts/lint-all.sh |

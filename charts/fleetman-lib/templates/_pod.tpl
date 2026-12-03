{{/*
Pod template commun au Deployment et au StatefulSet.
Securite conforme au profil "restricted" des Pod Security Standards, non modifiable
par les values : non-root, seccomp RuntimeDefault, pas d'elevation de privileges,
toutes les capacites retirees, racine en lecture seule, pas de token d'API.

Pourquoi un runAsUser explicite : les images supinfo4kube n'ont pas d'instruction
USER, elles tournent donc en root (UID 0). Avec runAsNonRoot: true et sans runAsUser,
le kubelet refuse de demarrer le conteneur (CreateContainerConfigError :
"container has runAsNonRoot and image will run as root"). D'ou un UID/GID numerique
non nul, 10001 par defaut, surchargeable par podSecurityContext.runAsUser/runAsGroup.

Seule exception possible : netBindService: true ajoute NET_BIND_SERVICE
(la seule capacite admise par le profil restricted).
*/}}
{{- define "fleetman-lib.podTemplate" -}}
{{- $psc := .Values.podSecurityContext | default dict -}}
{{- $res := .Values.resources | default dict -}}
{{- $ts := .Values.topologySpread | default dict -}}
{{- $uid := ternary $psc.runAsUser 10001 (hasKey $psc "runAsUser") -}}
{{- $gid := ternary $psc.runAsGroup 10001 (hasKey $psc "runAsGroup") -}}
metadata:
  labels:
    {{- include "fleetman-lib.labels" . | nindent 4 }}
  {{- with .Values.configFiles }}
  annotations:
    checksum/config: {{ toYaml . | sha256sum }}
  {{- end }}
spec:
  automountServiceAccountToken: false
  enableServiceLinks: false
  securityContext:
    runAsNonRoot: true
    runAsUser: {{ include "fleetman-lib.checkId" (list "runAsUser" $uid) }}
    runAsGroup: {{ include "fleetman-lib.checkId" (list "runAsGroup" $gid) }}
    {{- with $psc.fsGroup }}
    fsGroup: {{ . }}
    {{- end }}
    seccompProfile:
      type: RuntimeDefault
  {{- with .Values.nodeSelector }}
  nodeSelector:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .Values.tolerations }}
  tolerations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- if $ts.enabled }}
  topologySpreadConstraints:
    - maxSkew: {{ $ts.maxSkew | default 1 }}
      topologyKey: kubernetes.io/hostname
      whenUnsatisfiable: DoNotSchedule
      nodeTaintsPolicy: Honor
      labelSelector:
        matchLabels:
          {{- include "fleetman-lib.selectorLabels" . | nindent 10 }}
      matchLabelKeys:
        - pod-template-hash
  {{- end }}
  containers:
    - name: {{ include "fleetman-lib.fullname" . }}
      image: {{ include "fleetman-lib.image" . }}
      imagePullPolicy: {{ (.Values.image | default dict).pullPolicy | default "IfNotPresent" }}
      {{- with .Values.containerPorts }}
      ports:
        {{- range $name, $port := . }}
        - name: {{ $name }}
          containerPort: {{ $port }}
          protocol: TCP
        {{- end }}
      {{- end }}
      {{- with .Values.env }}
      env:
        {{- range $name, $value := . }}
        - name: {{ $name }}
          value: {{ $value | quote }}
        {{- end }}
      {{- end }}
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities:
          drop:
            - ALL
          {{- if .Values.netBindService }}
          add:
            - NET_BIND_SERVICE
          {{- end }}
      resources:
        requests:
          cpu: {{ required "resources.requests.cpu est obligatoire" (dig "requests" "cpu" "" $res) | quote }}
          memory: {{ required "resources.requests.memory est obligatoire" (dig "requests" "memory" "" $res) | quote }}
        limits:
          cpu: {{ required "resources.limits.cpu est obligatoire" (dig "limits" "cpu" "" $res) | quote }}
          memory: {{ required "resources.limits.memory est obligatoire" (dig "limits" "memory" "" $res) | quote }}
      {{- with .Values.startupProbe }}
      startupProbe:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      livenessProbe:
        {{- toYaml (required "livenessProbe est obligatoire" .Values.livenessProbe) | nindent 8 }}
      readinessProbe:
        {{- toYaml (required "readinessProbe est obligatoire" .Values.readinessProbe) | nindent 8 }}
      {{- with (include "fleetman-lib.volumeMounts" . | trim) }}
      volumeMounts:
        {{- . | nindent 8 }}
      {{- end }}
  {{- with (include "fleetman-lib.volumes" . | trim) }}
  volumes:
    {{- . | nindent 4 }}
  {{- end }}
{{- end -}}

{{/*
UID/GID : nombre strictement positif (0 = root, refuse par le profil restricted).
Usage : include "fleetman-lib.checkId" (list "runAsUser" $valeur)
*/}}
{{- define "fleetman-lib.checkId" -}}
{{- $champ := index . 0 -}}
{{- $v := index . 1 -}}
{{- if not (or (kindIs "int" $v) (kindIs "int64" $v) (kindIs "float64" $v)) -}}
{{- fail (printf "podSecurityContext.%s doit etre un nombre (UID/GID numerique)" $champ) -}}
{{- end -}}
{{- if le (int $v) 0 -}}
{{- fail (printf "podSecurityContext.%s doit etre > 0 (0 = root)" $champ) -}}
{{- end -}}
{{- int $v -}}
{{- end -}}

{{/*
Nom de volume derive d'un chemin, valide DNS-1123 et stable :
/tmp -> tmp, /var/cache/nginx -> var-cache-nginx.
Refuse "/" et les noms reserves par la lib (config, data, secret-*).
*/}}
{{- define "fleetman-lib.writableDirName" -}}
{{- $name := . | trimPrefix "/" | trimSuffix "/" | lower | replace "/" "-" | replace "_" "-" | replace "." "-" | trunc 63 | trimSuffix "-" -}}
{{- if not $name -}}
{{- fail (printf "writableDirs : chemin '%s' invalide" .) -}}
{{- end -}}
{{- if or (has $name (list "config" "data")) (hasPrefix "secret-" $name) -}}
{{- fail (printf "writableDirs : '%s' donne le nom de volume '%s', reserve par la lib" . $name) -}}
{{- end -}}
{{- $name -}}
{{- end -}}

{{/*
Points de montage : dossiers inscriptibles (emptyDir), fichiers de config,
Secrets en fichiers, et volume persistant du StatefulSet.
*/}}
{{- define "fleetman-lib.volumeMounts" -}}
{{- range $path := .Values.writableDirs }}
- name: {{ include "fleetman-lib.writableDirName" $path }}
  mountPath: {{ $path }}
{{- end }}
{{- range $file, $cfg := .Values.configFiles }}
- name: config
  mountPath: {{ required (printf "configFiles.%s.mountPath est obligatoire" $file) $cfg.mountPath }}
  subPath: {{ $file }}
  readOnly: true
{{- end }}
{{- range $name, $s := .Values.secretFiles }}
- name: secret-{{ $name }}
  mountPath: {{ required (printf "secretFiles.%s.mountPath est obligatoire" $name) $s.mountPath }}
  readOnly: true
{{- end }}
{{- with .Values.persistence }}
- name: data
  mountPath: {{ required "persistence.mountPath est obligatoire" .mountPath }}
{{- end }}
{{- end -}}

{{/*
Volumes du pod (le volume "data" vient des volumeClaimTemplates du StatefulSet).
*/}}
{{- define "fleetman-lib.volumes" -}}
{{- range $path := .Values.writableDirs }}
- name: {{ include "fleetman-lib.writableDirName" $path }}
  emptyDir: {}
{{- end }}
{{- if .Values.configFiles }}
- name: config
  configMap:
    name: {{ include "fleetman-lib.fullname" . }}
{{- end }}
{{- range $name, $s := .Values.secretFiles }}
- name: secret-{{ $name }}
  secret:
    secretName: {{ required (printf "secretFiles.%s.secretName est obligatoire" $name) $s.secretName }}
    defaultMode: 256 # 0400 en octal : lecture seule pour le proprietaire
    {{- with $s.items }}
    items:
      {{- range $key, $path := . }}
      - key: {{ $key }}
        path: {{ $path }}
      {{- end }}
    {{- end }}
{{- end }}
{{- end -}}

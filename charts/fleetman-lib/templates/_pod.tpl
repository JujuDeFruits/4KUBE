{{/*
Pod template commun au Deployment et au StatefulSet.
Securite imposee, non modifiable par les values : non-root, seccomp RuntimeDefault,
pas d'elevation, capacites retirees, racine en lecture seule, pas de token d'API.
Seule exception possible : addCapabilities (ex. NET_BIND_SERVICE, seule capacite
admise par le profil restricted).
*/}}
{{- define "fleetman-lib.podTemplate" -}}
{{- $psc := .Values.podSecurityContext | default dict -}}
{{- $res := .Values.resources | default dict -}}
{{- $ts := .Values.topologySpread | default dict -}}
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
    runAsUser: {{ required "podSecurityContext.runAsUser est obligatoire" $psc.runAsUser }}
    {{- with $psc.runAsGroup }}
    runAsGroup: {{ . }}
    {{- end }}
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
          {{- with .Values.addCapabilities }}
          add:
            {{- toYaml . | nindent 12 }}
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
Points de montage : dossiers inscriptibles (emptyDir), fichiers de config,
Secrets en fichiers, et volume persistant du StatefulSet.
*/}}
{{- define "fleetman-lib.volumeMounts" -}}
{{- range $name, $path := .Values.writableDirs }}
- name: {{ $name }}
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
{{- range $name, $path := .Values.writableDirs }}
- name: {{ $name }}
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

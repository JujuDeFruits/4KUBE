{{/*
Nom des objets = nom du chart (ex. fleetman-queue).
Les applications joignent les Services par ce nom exact.
*/}}
{{- define "fleetman-lib.fullname" -}}
{{- .Chart.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Labels de selector : minimaux et stables (champ immuable apres la 1re installation).
*/}}
{{- define "fleetman-lib.selectorLabels" -}}
app.kubernetes.io/name: {{ include "fleetman-lib.fullname" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/*
Labels standards, poses sur tous les objets.
*/}}
{{- define "fleetman-lib.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name (.Chart.Version | replace "+" "_") | trunc 63 | trimSuffix "-" }}
{{ include "fleetman-lib.selectorLabels" . }}
app.kubernetes.io/version: {{ include "fleetman-lib.imageTag" . | quote }}
app.kubernetes.io/component: {{ required "component est obligatoire" .Values.component }}
app.kubernetes.io/part-of: fleetman
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/*
Tag d'image : obligatoire et jamais "latest".
*/}}
{{- define "fleetman-lib.imageTag" -}}
{{- $image := .Values.image | default dict -}}
{{- $tag := toString (required "image.tag est obligatoire (version figee)" $image.tag) -}}
{{- if eq $tag "latest" -}}
{{- fail "image.tag : 'latest' est interdit, fige une version" -}}
{{- end -}}
{{- $tag -}}
{{- end -}}

{{/*
Image complete repository:tag.
*/}}
{{- define "fleetman-lib.image" -}}
{{- $image := .Values.image | default dict -}}
{{- printf "%s:%s" (required "image.repository est obligatoire" $image.repository) (include "fleetman-lib.imageTag" .) -}}
{{- end -}}

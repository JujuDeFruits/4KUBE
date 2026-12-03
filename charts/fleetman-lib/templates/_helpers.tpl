{{/*
Nom de l'application = nom du chart (ex. fleetman-queue), pour le label app.kubernetes.io/name.
*/}}
{{- define "fleetman-lib.name" -}}
{{- .Chart.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Nom des objets : volontairement identique au nom (pas de prefixe de release),
car les applications joignent les Services par ce nom exact (ex. fleetman-queue).
*/}}
{{- define "fleetman-lib.fullname" -}}
{{- include "fleetman-lib.name" . -}}
{{- end -}}

{{/*
Labels de selector : minimaux et stables (champ immuable apres la 1re installation).
*/}}
{{- define "fleetman-lib.selectorLabels" -}}
app.kubernetes.io/name: {{ include "fleetman-lib.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/*
Labels standards, poses sur tous les objets.
*/}}
{{- define "fleetman-lib.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name (.Chart.Version | replace "+" "_") | trunc 63 | trimSuffix "-" }}
{{ include "fleetman-lib.selectorLabels" . }}
app.kubernetes.io/version: {{ include "fleetman-lib.imageTag" . | quote }}
app.kubernetes.io/component: {{ include "fleetman-lib.filled" (list "component" .Values.component) }}
app.kubernetes.io/part-of: fleetman
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/*
Valeur obligatoire et remplie : refuse l'absence et les placeholders du modele
(<A_REMPLACER>), pour qu'un oubli casse le lint au lieu de partir en production.
Usage : include "fleetman-lib.filled" (list "image.tag" $valeur)
*/}}
{{- define "fleetman-lib.filled" -}}
{{- $champ := index . 0 -}}
{{- $v := toString (required (printf "%s est obligatoire" $champ) (index . 1)) -}}
{{- if or (contains "<" $v) (contains ">" $v) -}}
{{- fail (printf "%s : remplace le placeholder %s par une vraie valeur" $champ $v) -}}
{{- end -}}
{{- $v -}}
{{- end -}}

{{/*
Tag d'image : obligatoire, rempli, et jamais "latest".
*/}}
{{- define "fleetman-lib.imageTag" -}}
{{- $image := .Values.image | default dict -}}
{{- $tag := include "fleetman-lib.filled" (list "image.tag (version figee)" $image.tag) -}}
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
{{- printf "%s:%s" (include "fleetman-lib.filled" (list "image.repository" $image.repository)) (include "fleetman-lib.imageTag" .) -}}
{{- end -}}

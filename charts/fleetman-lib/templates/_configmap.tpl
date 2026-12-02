{{/*
ConfigMap des fichiers de config (rendue seulement si configFiles n'est pas vide).
Le pod porte l'annotation checksum/config : un changement de config relance les pods.
*/}}
{{- define "fleetman-lib.configmap" -}}
{{- if .Values.configFiles -}}
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ include "fleetman-lib.fullname" . }}
  namespace: {{ .Release.Namespace }}
  labels:
    {{- include "fleetman-lib.labels" . | nindent 4 }}
data:
  {{- range $file, $cfg := .Values.configFiles }}
  {{ $file }}: |
    {{- required (printf "configFiles.%s.content est obligatoire" $file) $cfg.content | trimSuffix "\n" | nindent 4 }}
  {{- end }}
{{- end -}}
{{- end -}}

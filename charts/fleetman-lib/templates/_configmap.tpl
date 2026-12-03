{{/*
ConfigMap generique : une cle par fichier (configFiles: { nom-du-fichier: contenu }).
Elle est montee sur le dossier configMountPath, sans subPath : un subPath n'est
jamais mis a jour. Le pod porte l'annotation checksum/config, donc un changement
de config relance les pods (nginx, par exemple, ne relit pas sa config tout seul).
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
  {{- range $file, $content := .Values.configFiles }}
  {{ $file }}: |
    {{- required (printf "configFiles.%s est vide" $file) $content | trimSuffix "\n" | nindent 4 }}
  {{- end }}
{{- end -}}
{{- end -}}

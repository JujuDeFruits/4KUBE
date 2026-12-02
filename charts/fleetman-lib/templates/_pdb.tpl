{{/*
PodDisruptionBudget : refuse un minAvailable >= replicaCount,
qui bloquerait tout drain de noeud.
*/}}
{{- define "fleetman-lib.pdb" -}}
{{- $pdb := .Values.podDisruptionBudget | default dict -}}
{{- if $pdb.enabled -}}
{{- $min := int ($pdb.minAvailable | default 1) -}}
{{- $replicas := int (required "replicaCount est obligatoire" .Values.replicaCount) -}}
{{- if ge $min $replicas -}}
{{- fail (printf "podDisruptionBudget.minAvailable (%d) doit etre < replicaCount (%d)" $min $replicas) -}}
{{- end -}}
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: {{ include "fleetman-lib.fullname" . }}
  namespace: {{ .Release.Namespace }}
  labels:
    {{- include "fleetman-lib.labels" . | nindent 4 }}
spec:
  minAvailable: {{ $min }}
  selector:
    matchLabels:
      {{- include "fleetman-lib.selectorLabels" . | nindent 6 }}
{{- end -}}
{{- end -}}

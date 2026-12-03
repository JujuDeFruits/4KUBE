{{/*
PodDisruptionBudget optionnel : minAvailable OU maxUnavailable.
Refuse les valeurs qui bloqueraient tout drain de noeud (cours 9) :
minAvailable >= replicaCount, ou maxUnavailable = 0.
Les pourcentages ("50%") sont acceptes tels quels.
*/}}
{{- define "fleetman-lib.pdb" -}}
{{- $pdb := .Values.podDisruptionBudget | default dict -}}
{{- if $pdb.enabled -}}
{{- if and (hasKey $pdb "minAvailable") (hasKey $pdb "maxUnavailable") -}}
{{- fail "podDisruptionBudget : minAvailable OU maxUnavailable, pas les deux" -}}
{{- end -}}
{{- $replicas := int (required "replicaCount est obligatoire" .Values.replicaCount) -}}
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: {{ include "fleetman-lib.fullname" . }}
  namespace: {{ .Release.Namespace }}
  labels:
    {{- include "fleetman-lib.labels" . | nindent 4 }}
spec:
  {{- if hasKey $pdb "maxUnavailable" }}
  {{- $max := $pdb.maxUnavailable }}
  {{- if and (not (kindIs "string" $max)) (le (int $max) 0) }}
  {{- fail "podDisruptionBudget.maxUnavailable doit etre > 0 (0 bloque tout drain)" }}
  {{- end }}
  maxUnavailable: {{ $max }}
  {{- else }}
  {{- $min := $pdb.minAvailable | default 1 }}
  {{- if and (not (kindIs "string" $min)) (ge (int $min) $replicas) }}
  {{- fail (printf "podDisruptionBudget.minAvailable (%d) doit etre < replicaCount (%d), sinon tout drain est bloque" (int $min) $replicas) }}
  {{- end }}
  minAvailable: {{ $min }}
  {{- end }}
  selector:
    matchLabels:
      {{- include "fleetman-lib.selectorLabels" . | nindent 6 }}
{{- end -}}
{{- end -}}

{{/*
Service interne uniquement : ClusterIP, ou headless pour un StatefulSet.
Le type n'est volontairement pas parametrable (exposition = Gateway API).
*/}}
{{- define "fleetman-lib.service" -}}
{{- $svc := .Values.service | default dict -}}
apiVersion: v1
kind: Service
metadata:
  name: {{ include "fleetman-lib.fullname" . }}
  namespace: {{ .Release.Namespace }}
  labels:
    {{- include "fleetman-lib.labels" . | nindent 4 }}
spec:
  type: ClusterIP
  {{- if $svc.headless }}
  clusterIP: None
  {{- end }}
  selector:
    {{- include "fleetman-lib.selectorLabels" . | nindent 4 }}
  ports:
    {{- range $name, $port := required "service.ports est obligatoire" $svc.ports }}
    {{- if not (hasKey ($.Values.containerPorts | default dict) $name) }}
    {{- fail (printf "service.ports.%s : aucun port '%s' dans containerPorts (targetPort introuvable)" $name $name) }}
    {{- end }}
    - name: {{ $name }}
      port: {{ $port }}
      targetPort: {{ $name }}
      protocol: TCP
    {{- end }}
{{- end -}}

{{/*
StatefulSet : base de donnees, avec un volume persistant par pod.
Attention : volumeClaimTemplates est immuable, et local-path ne permet pas
d'agrandir un volume, donc persistence.size doit etre bien choisi des le depart.
*/}}
{{- define "fleetman-lib.statefulset" -}}
{{- $p := required "persistence est obligatoire pour un StatefulSet" .Values.persistence -}}
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: {{ include "fleetman-lib.fullname" . }}
  namespace: {{ .Release.Namespace }}
  labels:
    {{- include "fleetman-lib.labels" . | nindent 4 }}
spec:
  serviceName: {{ include "fleetman-lib.fullname" . }}
  replicas: {{ required "replicaCount est obligatoire" .Values.replicaCount }}
  {{- with .Values.minReadySeconds }}
  minReadySeconds: {{ . }}
  {{- end }}
  selector:
    matchLabels:
      {{- include "fleetman-lib.selectorLabels" . | nindent 6 }}
  template:
    {{- include "fleetman-lib.podTemplate" . | nindent 4 }}
  volumeClaimTemplates:
    - metadata:
        name: data
        labels:
          {{- include "fleetman-lib.selectorLabels" . | nindent 10 }}
      spec:
        accessModes:
          - ReadWriteOnce
        {{- with $p.storageClassName }}
        storageClassName: {{ . }}
        {{- end }}
        resources:
          requests:
            storage: {{ required "persistence.size est obligatoire" $p.size }}
{{- end -}}

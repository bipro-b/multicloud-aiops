{{- define "svc.name" -}}
{{- default .Release.Name .Values.name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "svc.selectorLabels" -}}
app.kubernetes.io/name: {{ include "svc.name" . }}
{{- end -}}

{{- define "svc.labels" -}}
{{ include "svc.selectorLabels" . }}
app.kubernetes.io/version: {{ .Values.image.tag | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: multicloud-aiops
cloud: {{ .Values.cloud | quote }}
{{- end -}}

{{- define "svc.metricsPort" -}}
{{- default .Values.port .Values.metricsPort -}}
{{- end -}}

{{- define "svc.probePort" -}}
{{- default (include "svc.metricsPort" .) .Values.probes.port -}}
{{- end -}}

{{- define "svc.env" -}}
- name: CLOUD
  value: {{ .Values.cloud | quote }}
- name: APP_VERSION
  value: {{ .Values.image.tag | quote }}
{{- range $k, $v := .Values.env }}
- name: {{ $k }}
  value: {{ $v | quote }}
{{- end }}
{{- range .Values.secretEnv }}
- name: {{ .name }}
  valueFrom:
    secretKeyRef:
      name: {{ .secretName }}
      key: {{ .key }}
{{- end }}
{{- end -}}

{{/* Shared pod template for Deployment and Rollout */}}
{{- define "svc.podTemplate" -}}
metadata:
  labels:
    {{- include "svc.labels" . | nindent 4 }}
spec:
  serviceAccountName: {{ include "svc.name" . }}
  automountServiceAccountToken: false  # none of the services call the K8s API
  terminationGracePeriodSeconds: {{ .Values.terminationGracePeriodSeconds }}
  securityContext:
    {{- toYaml .Values.podSecurityContext | nindent 4 }}
  {{- with .Values.nodeSelector }}
  nodeSelector:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .Values.tolerations }}
  tolerations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  topologySpreadConstraints:
    - maxSkew: 1
      topologyKey: topology.kubernetes.io/zone
      whenUnsatisfiable: ScheduleAnyway
      labelSelector:
        matchLabels:
          {{- include "svc.selectorLabels" . | nindent 10 }}
    - maxSkew: 1
      topologyKey: kubernetes.io/hostname
      whenUnsatisfiable: ScheduleAnyway
      labelSelector:
        matchLabels:
          {{- include "svc.selectorLabels" . | nindent 10 }}
  containers:
    - name: app
      image: "{{ .Values.image.repository }}:{{ .Values.image.tag }}"
      imagePullPolicy: {{ .Values.image.pullPolicy }}
      {{- with .Values.command }}
      command:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with .Values.args }}
      args:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      ports:
        - name: http
          containerPort: {{ .Values.port }}
        {{- if and .Values.metricsPort (ne (int .Values.metricsPort) (int .Values.port)) }}
        - name: metrics
          containerPort: {{ .Values.metricsPort }}
        {{- end }}
      env:
        {{- include "svc.env" . | nindent 8 }}
      startupProbe:
        httpGet: { path: {{ .Values.probes.liveness }}, port: {{ include "svc.probePort" . }} }
        periodSeconds: 2
        failureThreshold: 30
      livenessProbe:
        httpGet: { path: {{ .Values.probes.liveness }}, port: {{ include "svc.probePort" . }} }
        periodSeconds: 10
        failureThreshold: 3
      readinessProbe:
        httpGet: { path: {{ .Values.probes.readiness }}, port: {{ include "svc.probePort" . }} }
        periodSeconds: 5
        failureThreshold: 2
      lifecycle:
        # Let load balancers deregister the pod before SIGTERM (zero-downtime rollouts).
        preStop:
          sleep:
            seconds: 5
      resources:
        {{- toYaml .Values.resources | nindent 8 }}
      securityContext:
        {{- toYaml .Values.securityContext | nindent 8 }}
      volumeMounts:
        - name: tmp
          mountPath: /tmp
  volumes:
    - name: tmp
      emptyDir: {}
{{- end -}}

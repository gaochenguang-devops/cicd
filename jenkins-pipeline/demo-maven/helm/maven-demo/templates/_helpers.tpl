{{/*
  maven-demo 的命名与标签约定
  名字固定成 maven-demo：Deployment.selector 不可变，必须和历史资源对齐
*/}}
{{- define "maven-demo.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "maven-demo.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- include "maven-demo.name" . -}}
{{- end -}}
{{- end -}}

{{/* 资源元数据标签（不含 pod 标签，pod 只需要 app 以匹配 selector） */}}
{{- define "maven-demo.labels" -}}
app: {{ include "maven-demo.fullname" . }}
app.kubernetes.io/name: {{ include "maven-demo.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
managed-by: {{ .Values.managedBy | default "jenkins" }}
{{- end -}}
{{/*
Política de sync comum a todas as Applications filhas:
- automated prune + selfHeal: o cluster segue o Git (o que sai do Git sai do cluster; mudança manual é desfeita)
- CreateNamespace: o Argo CD cria o namespace de destino
- ServerSideApply: CRDs grandes (Traefik, cert-manager) passam do limite de annotation do apply comum
- retry: na primeira subida, uma app pode depender de CRDs que outra ainda está instalando
*/}}
{{- define "apps.syncPolicy" -}}
syncPolicy:
  automated:
    prune: true
    selfHeal: true
  syncOptions:
    - CreateNamespace=true
    - ServerSideApply=true
  retry:
    limit: 10
    backoff:
      duration: 10s
      factor: 2
      maxDuration: 3m
{{- end }}

{{/* Fonte "values": o próprio repositório, para os charts lerem gitops/plataforma/<app>/values.yaml */}}
{{- define "apps.valuesSource" -}}
- repoURL: {{ .Values.repoURL | quote }}
  targetRevision: {{ .Values.targetRevision | quote }}
  ref: values
{{- end }}

{{/*
Cabeçalho comum de toda Application filha. Parâmetros: nome, onda (sync-wave) e, para CRDs muito
grandes, serverSideDiff (o diff é feito pelo próprio servidor).
- namespace argocd: é onde o Argo CD procura as Applications
- finalizer: apagar a Application apaga o que ela criou (o make down depende disso)
*/}}
{{- define "apps.cabecalho" -}}
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: {{ .nome }}
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: {{ .onda | quote }}
    {{- if .serverSideDiff }}
    argocd.argoproj.io/compare-options: ServerSideDiff=true
    {{- end }}
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
{{- end }}

{{/* Fonte no próprio repositório (charts e manifests de gitops/). Parâmetros: raiz (.) e path */}}
{{- define "apps.fonteGit" -}}
source:
  repoURL: {{ .raiz.Values.repoURL | quote }}
  targetRevision: {{ .raiz.Values.targetRevision | quote }}
  path: {{ .path }}
{{- end }}

{{/* Destino no próprio cluster e a política de sync. Parâmetros: raiz (.) e namespace */}}
{{- define "apps.destino" -}}
destination:
  server: https://kubernetes.default.svc
  namespace: {{ .namespace }}
{{ include "apps.syncPolicy" .raiz }}
{{- end }}

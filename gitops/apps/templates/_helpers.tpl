{{/*
Política de sync comum a todas as Applications filhas:
- automated prune + selfHeal: o cluster segue o Git (o que sai do Git sai do cluster; mudança manual é desfeita)
- CreateNamespace: o Argo CD cria o namespace de destino
- ServerSideApply: CRDs grandes (Traefik, cert-manager, Kyverno) passam do limite de annotation do apply comum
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

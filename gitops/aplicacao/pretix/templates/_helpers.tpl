{{/* Endereços internos (DNS do Kubernetes: <service>.<namespace>.svc.cluster.local) */}}
{{- define "pretix.dbHost" -}}pretix-db-rw.{{ .Values.namespaces.banco }}.svc.cluster.local{{- end }}
{{- define "pretix.valkey" -}}redis://valkey.{{ .Values.namespaces.banco }}.svc.cluster.local:6379{{- end }}

{{/*
Configuração do Pretix por variável de ambiente: PRETIX_<SEÇÃO>_<CHAVE> equivale à chave do pretix.cfg.
Usada pelos dois contêineres do pod (web e cron).
*/}}
{{- define "pretix.env" -}}
- name: PRETIX_PRETIX_URL
  value: "https://{{ .Values.pretix.host }}.{{ .Values.domain }}"
- name: PRETIX_PRETIX_INSTANCE_NAME
  value: "Inscrições"
- name: PRETIX_PRETIX_CURRENCY
  value: BRL
# O Traefik vê o IP real (externalTrafficPolicy Local) e o manda em X-Forwarded-For; o TLS termina
# nele, então o Pretix precisa confiar no X-Forwarded-Proto para saber que o acesso foi em HTTPS.
- name: PRETIX_PRETIX_TRUST_X_FORWARDED_FOR
  value: "true"
- name: PRETIX_PRETIX_TRUST_X_FORWARDED_PROTO
  value: "true"
- name: PRETIX_LOCALE_DEFAULT
  value: pt-br
- name: PRETIX_LOCALE_TIMEZONE
  value: America/Sao_Paulo
# A tradução pt-BR ainda é marcada como "em incubação" no Pretix e fica escondida sem esta opção
- name: PRETIX_LANGUAGES_ALLOW_INCUBATING
  value: pt-br
- name: PRETIX_DATABASE_BACKEND
  value: postgresql
- name: PRETIX_DATABASE_NAME
  value: pretix
- name: PRETIX_DATABASE_HOST
  value: {{ include "pretix.dbHost" . | quote }}
- name: PRETIX_DATABASE_USER
  valueFrom:
    secretKeyRef:
      name: pretix-db-credenciais
      key: username
- name: PRETIX_DATABASE_PASSWORD
  valueFrom:
    secretKeyRef:
      name: pretix-db-credenciais
      key: password
# Valkey: cache no banco 0, fila de tarefas (Celery) no 1, resultados no 2
- name: PRETIX_REDIS_LOCATION
  value: "{{ include "pretix.valkey" . }}/0"
- name: PRETIX_REDIS_SESSIONS
  value: "true"
- name: PRETIX_CELERY_BROKER
  value: "{{ include "pretix.valkey" . }}/1"
- name: PRETIX_CELERY_BACKEND
  value: "{{ include "pretix.valkey" . }}/2"
{{- end }}

{{/* Endereços internos (DNS do Kubernetes: <service>.<namespace>.svc.cluster.local) */}}
{{- define "pretix.dbHost" -}}pretix-db-rw.{{ .Values.namespaces.banco }}.svc.cluster.local{{- end }}
{{- define "pretix.valkey" -}}redis://valkey.{{ .Values.namespaces.banco }}.svc.cluster.local:6379{{- end }}

{{/*
Configuração do Pretix por variável de ambiente: PRETIX_<SEÇÃO>_<CHAVE> equivale à chave do pretix.cfg.
Usada pelos dois contêineres do pod (web e cron).
*/}}
{{- define "pretix.env" -}}
- name: PRETIX_PRETIX_URL
  value: "https://{{ include "pretix.host" . }}"
- name: PRETIX_PRETIX_INSTANCE_NAME
  value: "Inscrições"
- name: PRETIX_PRETIX_CURRENCY
  value: BRL
# E-mail: vai para o Mailpit (servidor de teste, em services), que guarda e mostra sem entregar
- name: PRETIX_MAIL_HOST
  value: {{ .Values.email.host | quote }}
- name: PRETIX_MAIL_PORT
  value: {{ .Values.email.port | quote }}
- name: PRETIX_MAIL_FROM
  value: "{{ .Values.email.remetente }}@{{ .Values.domain }}"
# O Traefik vê o IP real (externalTrafficPolicy Local) e o manda em X-Forwarded-For; o TLS termina
# nele, então o Pretix precisa confiar no X-Forwarded-Proto para saber que o acesso foi em HTTPS.
- name: PRETIX_PRETIX_TRUST_X_FORWARDED_FOR
  value: "true"
- name: PRETIX_PRETIX_TRUST_X_FORWARDED_PROTO
  value: "true"
# Português de Portugal: a tradução pt-BR ainda é "em incubação" no Pretix, e a imagem oficial não
# gera os arquivos estáticos dela (liberar pt-br derrubava as páginas com "Missing staticfiles manifest
# entry for 'jsi18n/pt-br/djangojs.js'"). pt-BR fica para a imagem própria (docs/decisions/0011).
- name: PRETIX_LOCALE_DEFAULT
  value: pt-pt
- name: PRETIX_LOCALE_TIMEZONE
  value: America/Sao_Paulo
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

{{/* Endereço público do Pretix (inscricoes.<domínio>) */}}
{{- define "pretix.host" -}}{{ .Values.pretix.host }}.{{ .Values.domain }}{{- end }}

{{/*
Contêiner sem privilégio nenhum (nível restricted do Pod Security). Vale para o migrate e o cron; o
contêiner web não: a imagem oficial usa sudo para subir o nginx (ADR 0011).
*/}}
{{- define "pretix.semPrivilegio" -}}
securityContext:
  runAsNonRoot: true
  runAsUser: 15371
  allowPrivilegeEscalation: false
  capabilities:
    drop: [ALL]
{{- end }}

{{/*
Probe HTTP no /healthcheck/. O Pretix responde 400 para domínio desconhecido, e o kubelet chama pelo
IP do pod: o cabeçalho Host leva o domínio público.
*/}}
{{- define "pretix.probeHttp" -}}
httpGet:
  path: /healthcheck/
  port: http
  httpHeaders:
    - name: Host
      value: {{ include "pretix.host" . | quote }}
{{- end }}

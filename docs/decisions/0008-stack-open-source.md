# 0008 - Stack de observabilidade e o que ficou de fora

## Decisão

| Sinal                         | Ferramenta                                                                                                        |
|-------------------------------|-------------------------------------------------------------------------------------------------------------------|
| Métricas e alertas            | kube-prometheus-stack (Prometheus Operator, Prometheus, Alertmanager, Grafana, node-exporter, kube-state-metrics) |
| Logs                          | Loki (monolítico) + Grafana Alloy (DaemonSet)                                                                     |
| Disponibilidade vista de fora | `Watchdog` do Alertmanager para um dead man's switch externo (healthchecks.io)                                    |
| Notificação                   | Alertmanager → Telegram                                                                                           |

Tudo é visto num Grafana só, com correlação métrica → log. Traces, Uptime Kuma e e-mail saíram na revisão de escopo ([0009](0009-escopo-simplificado.md)).

## O que ficou de fora e por quê

| Ferramenta                                   | Onde eu uso                   | Por que não aqui                                                                                                                                |
|----------------------------------------------|-------------------------------|-------------------------------------------------------------------------------------------------------------------------------------------------|
| SigNoz                                       | Trabalho (agente `k8s-infra`) | Self-hosted exige ClickHouse (~3–4 GB) e não tem canal nativo para Telegram. Seria uma segunda interface ao lado do Grafana                     |
| blackbox exporter / Uptime Kuma              | —                             | Dentro do cluster, morrem junto com ele. O `Watchdog` externo cobre o "está no ar?" ([0009](0009-escopo-simplificado.md))                       |
| Kyverno                                      | Estudo (`eks-gitops-config`)  | O Pod Security Admission nativo cobre root e privilégio ([0009](0009-escopo-simplificado.md))                                                   |
| Tempo + OpenTelemetry                        | Trabalho e estudo             | Exigiria instrumentar o Django ([0009](0009-escopo-simplificado.md))                                                                            |
| Velero                                       | Trabalho (backup diário)      | Com GitOps o estado do cluster já está no Git. O banco tem backup consistente próprio (Barman); snapshot de disco do Postgres não é consistente |
| Vault                                        | Trabalho                      | Veja a 0005                                                                                                                                     |
| Managed Prometheus / Cloud Logging para apps | —                             | Proprietários; o pedido é open source                                                                                                           |
| Keycloak (SSO)                               | Trabalho e estudo             | ~1 GB e horas de configuração; fica como evolução                                                                                               |
| Promtail                                     | —                             | Fim de vida; substituído pelo Alloy                                                                                                             |
| Bitnami (charts de banco)                    | Trabalho (MongoDB)            | Catálogo gratuito descontinuado em 2025; o banco é CloudNativePG                                                                                |

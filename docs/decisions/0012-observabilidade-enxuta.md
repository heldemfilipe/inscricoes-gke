# 0012 - Observabilidade enxuta: métricas pelo Traefik, logs pela API e Watchdog externo

## Contexto

A observabilidade precisa responder três perguntas:
- o Pretix está no ar?
- está lento ou dando erro?
- o banco tem réplica e backup em dia?

E precisa avisar alguém quando a resposta é "não". Tudo isso num cluster de 3 nós spot, no trial, sem serviço pago e com o escopo enxuto da [0009](0009-escopo-simplificado.md).

## Decisão

- **kube-prometheus-stack** para métricas, alertas e telas: Prometheus, Alertmanager, Grafana, node-exporter e kube-state-metrics, num chart só.
- **Métricas do Pretix pelo Traefik (método RED):** requisições, erros e latência por rota, medidos na entrada. O `/metrics` do próprio Pretix ficou de fora, porque exige o domínio no `Host` e senha.
- **Loki monolítico** com disco local, e **Alloy lendo os logs pela API do Kubernetes**, num Deployment de 1 réplica.
- **Retenção:** 7 dias de métricas e de logs, cada um num disco de 10 Gi.
- **Alertas só no Telegram.** O `Watchdog` vai a cada minuto para o **healthchecks.io**, que avisa se os pings pararem (dead man's switch).
- **Só o Grafana é público**, com login, sem cadastro aberto e sem acesso anônimo. Prometheus e Alertmanager, que não têm login próprio, ficam acessíveis só por `kubectl port-forward`.
- **Grafana sem disco:** painéis e fontes de dados vêm do Git. O painel "Inscrições" é um ConfigMap; os do Traefik e do CloudNativePG são os oficiais do grafana.com.
- **Segredos selados** pelo `make`: a senha do admin do Grafana é gerada; token e chat_id do Telegram e URL do healthchecks.io são digitados sem eco. O Alertmanager os lê de arquivo e eles não aparecem na configuração.

## Alternativas descartadas

| Alternativa                                          | Por que não                                                                                                  |
|------------------------------------------------------|--------------------------------------------------------------------------------------------------------------|
| `/metrics` do Pretix                                 | Exige `Host` com o domínio e senha; o Traefik já dá tráfego, erro e latência, que é o que o alerta precisa   |
| Alloy em DaemonSet lendo `/var/log` do nó            | Precisa de `hostPath`, que o Pod Security `baseline` proíbe; com 3 nós, ler pela API custa pouco             |
| Loki com bucket no GCS                               | Mais uma service account com Workload Identity; 7 dias de logs de um site pequeno cabem num disco            |
| Google Cloud Monitoring/Logging (Managed Prometheus) | Não é open source e cobra por amostra acima da cota; o desafio pede tudo open source                         |
| Uptime Kuma ou checagem externa própria              | O healthchecks.io cobre "o cluster caiu?" sem mais uma peça no cluster ([0009](0009-escopo-simplificado.md)) |
| Grafana com disco                                    | Painéis feitos à mão somem num `make down` de qualquer jeito; no Git, sobem iguais em qualquer cluster       |

## Consequências

- **Um alerta cobre o monitoramento inteiro:** se Prometheus, Alertmanager ou o cluster param, os pings do Watchdog param e o aviso vem de fora.
- **Sem métricas de negócio** (pedidos pagos, vagas restantes): continuam no painel do próprio Pretix.
- **Os logs somem com o disco:** um `make down` apaga métricas e logs, o que é aceitável fora da época de inscrições.
- **Sem alta disponibilidade da observabilidade:** um nó spot retomado deixa o Prometheus ou o Loki fora por alguns minutos. O Watchdog só avisa se passar da tolerância de 5 minutos do healthchecks.io.
- **Os painéis oficiais vêm da internet** (grafana.com, pelo Cloud NAT) na subida do Grafana. Sem acesso, eles faltam, mas o painel "Inscrições" continua.

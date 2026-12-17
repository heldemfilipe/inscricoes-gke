# 04 - Etapa 4: observabilidade, arquivo por arquivo

Esta etapa responde três perguntas sobre as inscrições:
- **está no ar?**
- **está lento ou dando erro?**
- **os dados estão seguros?**

Ela também avisa no Telegram quando alguma resposta é "não". E, se o próprio cluster cair, quem avisa é um serviço de fora (o "dead man's switch").

Tudo fica no namespace `observability` ([0010](decisions/0010-namespaces-por-tipo.md)), menos o PodMonitor do banco, que fica junto dele, em `databases`.

## Como os dados andam

```mermaid
flowchart LR
  subgraph cluster[GKE]
    tr[Traefik] -->|métricas| prom[Prometheus]
    cm[cert-manager] -->|métricas| prom
    pg[(pretix-db)] -->|métricas + backup| prom
    ksm[kube-state-metrics<br/>node-exporter] --> prom
    pods[todos os pods] -->|logs pela API| alloy[Alloy] --> loki[Loki]
    prom --> am[Alertmanager]
    prom --> gf[Grafana]
    loki --> gf
  end
  am -->|alertas| tg([Telegram])
  am -->|Watchdog a cada 1 min| hc([healthchecks.io])
  hc -.->|se os pings param| voce([você])
  tr -->|grafana.*| gf
```

| Sinal    | Pergunta que responde       | Ferramenta                                           |
|----------|-----------------------------|------------------------------------------------------|
| Métricas | Quanto? Está piorando?      | Prometheus (7 dias, disco de 10 Gi)                  |
| Logs     | O que aconteceu?            | Alloy coleta, Loki guarda (7 dias, disco de 10 Gi)   |
| Alertas  | Preciso agir agora?         | Regras no Prometheus → Alertmanager → Telegram       |
| Telas    | Como está tudo, de uma vez? | Grafana, em `https://grafana.meu-retiro.duckdns.org` |

## O que é monitorado

| O quê                                   | Métrica                                                                       | De onde                         |
|-----------------------------------------|-------------------------------------------------------------------------------|---------------------------------|
| Pretix no ar                            | `kube_deployment_status_replicas_available`                                   | kube-state-metrics              |
| Tráfego, erros 5xx e latência do Pretix | `traefik_service_requests_total` e `traefik_service_request_duration_seconds` | Traefik (por rota)              |
| Banco no ar e réplica conectada         | `cnpg_collector_up` e `cnpg_pg_replication_streaming_replicas`                | CNPG, em cada instância         |
| Idade e falha do backup                 | `barman_cloud_cloudnative_pg_io_last_available_backup_timestamp`              | Plugin de backup                |
| Certificados                            | `certmanager_certificate_expiration_timestamp_seconds`                        | cert-manager                    |
| Nós, pods, discos, CPU e memória        | Tudo do node-exporter e do kube-state-metrics                                 | Padrão do kube-prometheus-stack |
| Logs de todos os contêineres            | Rótulos `namespace`, `pod`, `container` e `app`                               | Alloy → Loki                    |

**Por que as métricas do Pretix vêm do Traefik:** o Pretix tem um `/metrics` próprio, mas ele exige o domínio no cabeçalho `Host`, que o Prometheus não envia, e mais uma senha. O Traefik vê toda requisição que chega ao Pretix e já mede código de resposta e tempo, o chamado método RED: *Rate*, *Errors* e *Duration*.

## Alertas (`inscricoes-alertas`)

| Alerta                 | Quando dispara                                      | Gravidade |
|------------------------|-----------------------------------------------------|-----------|
| `PretixForaDoAr`       | Nenhuma réplica pronta por 2 min                    | critical  |
| `PretixErros5xx`       | Mais de 5% de respostas 5xx por 5 min               | warning   |
| `PretixLento`          | p95 acima de 2 s por 10 min                         | warning   |
| `BancoForaDoAr`        | Nenhuma instância do `pretix-db` responde por 2 min | critical  |
| `BancoSemReplica`      | Primário sem réplica conectada por 10 min           | warning   |
| `BackupAtrasado`       | Último backup completo com mais de 26 h             | warning   |
| `BackupFalhou`         | A tentativa mais recente falhou                     | warning   |
| `CertificadoVencendo`  | Menos de 14 dias para vencer (a renovação é com 30) | warning   |
| `CertificadoNaoPronto` | Certificado não emitido por 15 min                  | warning   |

Somam-se às cerca de 150 regras que o kube-prometheus-stack já traz: nó sem memória, pod em CrashLoop, disco enchendo, Prometheus sem conseguir coletar.

**Como o Alertmanager trata os alertas:**
- **Agrupa:** alertas com o mesmo nome no mesmo namespace viram uma mensagem só.
- **Inibe:** um `critical` cala o `warning` do mesmo problema.
- **Repete:** um alerta que continua ativo volta a cada 4 h.
- **Avisa a resolução:** quando o problema some, chega um "resolvido".

**Dead man's switch:** o `Watchdog` é um alerta que está **sempre disparando**. A rota dele não vai para o Telegram: vai para o healthchecks.io, a cada minuto. Se os pings param (cluster caído, Prometheus parado, Alertmanager parado), o healthchecks.io avisa você por fora. É a resposta para "quem monitora o monitor?".

## Arquivos

### `gitops/apps/templates/` (Applications novas)

| Arquivo                      | Onda | O que faz                                                                                |
|------------------------------|------|------------------------------------------------------------------------------------------|
| `kube-prometheus-stack.yaml` | 1    | Prometheus, Alertmanager, Grafana e coletores. Recebe do Terraform o endereço do Grafana |
| `loki.yaml`                  | 1    | Loki                                                                                     |
| `alloy.yaml`                 | 1    | Alloy                                                                                    |
| `alertas-e-paineis.yaml`     | 2    | Chart próprio (abaixo). Onda 2 porque usa os CRDs do Prometheus Operator                 |

O kube-prometheus-stack fica na onda 1 porque o webhook do operador usa um certificado do cert-manager (onda 0).

### `gitops/observabilidade/kube-prometheus-stack/values.yaml`

| Configuração                                                                 | Por quê                                                                                                                                                                                                 |
|------------------------------------------------------------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `kubeEtcd`, `kubeScheduler`, `kubeControllerManager`, `kubeProxy` desligados | O control plane é do Google e não deixa coletar. O Dataplane V2 (eBPF) não tem kube-proxy                                                                                                               |
| `kubeDns` ligado, `coreDns` desligado                                        | O GKE usa o kube-dns                                                                                                                                                                                    |
| `admissionWebhooks.certManager`                                              | O certificado do webhook vem do cert-manager, sem os Jobs de hook do Helm, que são frágeis com Argo CD                                                                                                  |
| `*SelectorNilUsesHelmValues: false`                                          | O Prometheus lê PodMonitor e PrometheusRule de qualquer namespace, sem exigir o label do release                                                                                                        |
| `retention: 7d`, `retentionSize: 8GB`, disco de 10 Gi                        | O que vier primeiro                                                                                                                                                                                     |
| `alertmanagerSpec.secrets`                                                   | Monta o Secret `alertmanager-segredos` em `/etc/alertmanager/secrets/`. O token, o chat_id e a URL são lidos de arquivo (`bot_token_file`, `chat_id_file`, `url_file`) e nunca aparecem na configuração |
| `grafana.admin.existingSecret`                                               | Usuário e senha do admin vêm do Secret selado `grafana-admin`                                                                                                                                           |
| `grafana.persistence: false`                                                 | Painéis e fontes de dados vêm do Git; o Grafana pode ser recriado a qualquer momento                                                                                                                    |
| `grafana.ini`                                                                | Sem cadastro aberto, sem acesso anônimo, cookie só em HTTPS, sem estatística para a Grafana Labs                                                                                                        |
| `additionalDataSources`                                                      | O Loki como fonte de logs, ao lado do Prometheus                                                                                                                                                        |
| `dashboards.oficiais`                                                        | Painéis oficiais do Traefik (17346) e do CloudNativePG (20417), baixados do grafana.com                                                                                                                 |

### `gitops/observabilidade/loki/values.yaml`

- **Modo monolítico:** um pod só recebe, guarda e consulta. Os componentes do modo escalável (`write`, `read`, `backend`) ficam zerados.
- **Disco local** (`filesystem`) com 10 Gi, e o compactor apaga o que passa de 7 dias. Num ambiente maior, os logs iriam para um bucket.
- **Peças desligadas**, por serem para Loki grande: gateway, caches em memcached, testes e o canary.
- O chart vem do repositório `grafana-community`. O do repositório `grafana` virou a versão Enterprise.

### `gitops/observabilidade/alloy/values.yaml`

- **Lê os logs pela API do Kubernetes** (`loki.source.kubernetes`), e não dos arquivos do nó. Assim, um Deployment com 1 réplica basta, **sem montar `/var/log` do host** (`hostPath`), que o Pod Security `baseline` proíbe.
- Roda sem root, com sistema de arquivos somente leitura. A única pasta gravável é um `emptyDir`, onde o Alloy guarda até onde já leu.
- A configuração tem 4 blocos, nesta ordem: descobrir os pods, transformar os metadados em rótulos (`namespace`, `pod`, `container`, `app`), ler os logs e enviar ao Loki.

### `gitops/observabilidade/alertas-e-paineis/` (chart próprio)

| Arquivo                                | O que faz                                                                                          |
|----------------------------------------|----------------------------------------------------------------------------------------------------|
| `values.yaml`                          | Os limites dos alertas (tempo fora do ar, % de erro, p95, horas de backup, dias de certificado)    |
| `templates/coleta.yaml`                | PodMonitors `traefik`, `cert-manager` e `pretix-db`: o que o Prometheus coleta além do padrão      |
| `templates/regras.yaml`                | PrometheusRule `inscricoes-alertas`                                                                |
| `templates/painel.yaml`                | ConfigMap `painel-inscricoes`, o painel "Inscrições" (veja abaixo)                                 |
| `templates/rota.yaml`                  | Certificado e rota HTTPS do Grafana                                                                |
| `templates/senha-grafana.yaml`         | Senha do admin, selada. **Gerado pelo `make seal-grafana`**                                        |
| `templates/segredos-alertmanager.yaml` | Token e chat_id do Telegram e URL do healthchecks.io, selados. **Gerado pelo `make seal-alertas`** |

**Por que os PodMonitors ficam aqui, e não nos charts do Traefik e do cert-manager:** eles precisam dos CRDs do Prometheus Operator. Ligados nos próprios charts, entrariam na onda 0, antes de o operador existir, e travariam a subida do Traefik num cluster novo.

**O painel "Inscrições"** (pasta *Inscrições* no Grafana), em 3 faixas:
1. **Pretix:** no ar ou fora, requisições por segundo, % de erros 5xx, latência p95, e os gráficos de requisições por código e de latência p50/p95/p99.
2. **Banco e backup:** instâncias no ar, réplicas conectadas, idade do último backup, atraso da réplica e conexões.
3. **Logs:** as linhas com `ERROR` ou `Traceback` do Pretix, direto do Loki.

### `Makefile`

| Alvo           | O que faz                                                                                                            |
|----------------|----------------------------------------------------------------------------------------------------------------------|
| `seal-grafana` | Gera a senha do admin do Grafana (`openssl rand`) e a sela. Ela não é impressa                                       |
| `seal-alertas` | Pede o token e o chat_id do Telegram e a URL do healthchecks.io, **sem mostrar na tela** (`read -s`), e sela os três |

## Como foi validado (antes de aplicar)

| Checagem                                                                               | Resultado                                                                                                                                                                |
|----------------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `helm template` dos 3 charts com os nossos valores e `helm lint` dos 2 charts próprios | OK. O Loki exigiu zerar `write`, `read` e `backend` no modo monolítico                                                                                                   |
| Nomes reais das métricas, lidos no cluster                                             | O Traefik nomeia o Pretix como `applications-pretix-<hash>@kubernetescrd`; as regras usam expressão regular. O plugin de backup expõe `barman_cloud_cloudnative_pg_io_*` |
| `amtool check-config` (Alertmanager 0.35.1) na configuração gerada                     | SUCCESS                                                                                                                                                                  |
| `amtool config routes test`                                                            | `Watchdog` → `watchdog`; `PretixForaDoAr` → `telegram`; `InfoInhibitor` → `null`                                                                                         |
| `promtool check rules` (Prometheus 3.9.1)                                              | SUCCESS: 9 regras                                                                                                                                                        |
| PodMonitors, PrometheusRule, Certificate e IngressRoute contra o schema dos CRDs       | Válidos, sem nenhum campo desconhecido                                                                                                                                   |
| `kubectl apply --dry-run=server` das Applications                                      | Todas aceitas                                                                                                                                                            |
| Recursos                                                                               | Cerca de 0,6 vCPU e 2,2 Gi a mais. Os nós estavam com cerca de 50% da CPU e 36% da memória reservadas                                                                    |
| Trivy                                                                                  | Limpo                                                                                                                                                                    |

## Como aplicar

1. **Telegram:** crie o bot e o canal de alertas, seguindo a seção [Bot e canal do Telegram](#bot-e-canal-do-telegram) no fim deste guia.
2. **healthchecks.io:**
   - crie uma conta e um *check* com **período de 1 minuto** e **tolerância de 5 minutos**;
   - copie a URL de ping (`https://hc-ping.com/...`);
   - em *Integrations*, ligue o aviso por e-mail ou pelo Telegram. O healthchecks.io tem um bot próprio, que pode entrar no mesmo canal.
3. **`make seal-grafana`** e **`make seal-alertas`**, este último colando os três valores. Faça commit dos dois arquivos gerados nesta branch. Sem eles, o Grafana e o Alertmanager ficam esperando o Secret.
4. **Merge do PR.** O Argo CD sobe a observabilidade em 3 a 5 minutos.
5. **Confira:**

```bash
kubectl -n observability get pods                    # tudo Running
kubectl -n observability get certificate grafana     # READY True
kubectl -n observability get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

6. **Grafana:** abra `https://grafana.meu-retiro.duckdns.org`, entre com `admin` e a senha do passo 5, e abra **Dashboards → Inscrições**.
7. **Teste o caminho até o Telegram** com um alerta de mentira, enviado direto ao Alertmanager:

```bash
kubectl -n observability port-forward svc/kube-prometheus-stack-alertmanager 9093 &
curl -XPOST localhost:9093/api/v2/alerts -H 'Content-Type: application/json' \
  -d '[{"labels":{"alertname":"TesteTelegram","severity":"warning"},"annotations":{"summary":"Teste do caminho de alertas"}}]'
```

   A mensagem chega em cerca de 30 segundos (o `group_wait`) e o "resolvido" uns 5 minutos depois, quando o alerta expira.

   Derrubar o Pretix com `kubectl scale` não serve de teste: o selfHeal do Argo CD volta para 1 réplica antes dos 2 minutos do `PretixForaDoAr`. E pausar a Application `pretix` também não, porque a `root` desfaz a pausa. O teste com falha real fica para a Etapa 6.

8. **Certificado com `Timeout during connect`:** se acontecer, `kubectl -n observability delete certificate grafana`, como nas etapas anteriores.

## Bot e canal do Telegram

Os alertas vão para um **canal privado**: só o bot publica, e quem precisa acompanhar entra como inscrito pelo link de convite.

### 1. Criar o bot

1. No Telegram, procure **@BotFather**, o bot oficial, com selo de verificado.
2. Mande `/newbot`.
3. Ele pede duas coisas:
   - **Nome:** o que aparece nas mensagens, por exemplo `Alertas Inscrições`.
   - **Username:** precisa terminar em `bot` e ser único, por exemplo `alertas_inscricoes_bot`.
4. Ele responde com o **token**, no formato `123456789:AAH...`.
   - Quem tem o token controla o bot.
   - Ele só entra no `make seal-alertas`: nunca num chat, print ou commit.
   - Se vazar, mande `/revoke` ao @BotFather para gerar outro.

### 2. Criar o canal

1. Menu do Telegram → **Novo canal**, com um nome como `Alertas - Inscrições`.
2. Tipo **Privado**.
3. Pule a etapa de adicionar inscritos. Convide as pessoas depois, pelo link.

### 3. Colocar o bot no canal

Num canal, o bot só publica se for **administrador**.

1. Abra o canal → nome no topo → **Administradores** → **Adicionar administrador**.
2. Procure o username do bot e selecione.
3. Deixe só a permissão **Publicar mensagens** e salve.

### 4. Descobrir o chat_id do canal

O Alertmanager precisa do **número** do canal: o campo `chat_id` só aceita número, e não o nome `@canal`.

1. Publique qualquer mensagem no canal, por exemplo `teste`.
2. No navegador, abra a URL abaixo, trocando `<TOKEN>` pelo token do bot:

```text
https://api.telegram.org/bot<TOKEN>/getUpdates
```

3. Procure `"channel_post"` e, dentro dele, `"chat":{"id":-100...`.
   - O chat_id é o número **inteiro, com o sinal de menos**, por exemplo `-1001234567890`.
   - Se vier só `{"ok":true,"result":[]}`, publique outra mensagem no canal e recarregue.

### 5. Testar antes de selar

Abra no navegador, trocando o token e o chat_id:

```text
https://api.telegram.org/bot<TOKEN>/sendMessage?chat_id=-1001234567890&text=Teste+de+alerta
```

| Resposta            | O que significa                              |
|---------------------|----------------------------------------------|
| Mensagem no canal   | O bot está pronto                            |
| `chat not found`    | chat_id errado, ou faltou o `-100` no início |
| `not enough rights` | O bot não é administrador do canal           |

Depois do teste, **apague do histórico do navegador** as duas URLs, porque elas têm o token.

### 6. Selar

Na branch desta etapa, `make seal-alertas` pede, sem mostrar na tela:
- o token;
- o chat_id, com o sinal de menos;
- a URL de ping do healthchecks.io.

O Watchdog não vai para o Telegram, e sim para o healthchecks.io. É lá, em *Integrations*, que se liga o aviso de "o cluster caiu".

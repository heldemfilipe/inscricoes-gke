# inscricoes-gke

Inscrições de retiros e congressos de igreja com [Pretix](https://pretix.eu) (open source) num cluster GKE criado em camadas com Terraform, entregue por GitOps (Argo CD) e observado com uma stack 100% open source: Prometheus, Grafana e Loki, com alertas no Telegram.

> **Status: em construção.** Etapas 1 a 4 **aplicadas no GCP**: cluster GKE 1.36.6 com 3 nós spot (desligados das 22h00 às 06h30), Argo CD v3.6.6, plataforma com HTTPS válido, o Pretix em `https://inscricoes.meu-retiro.duckdns.org`, com banco replicado e backup no GCS, e a observabilidade com alertas no Telegram. A Etapa 5 está escrita e validada, sem aplicar. O que não foi executado fica marcado como tal.

## Problema

Na igreja, as inscrições do retiro anual são feitas assim:

1. Um Google Forms coleta nome, idade e alojamento.
2. A pessoa paga por PIX e manda o comprovante no WhatsApp.
3. Alguém confere o extrato e marca na planilha quem pagou.

O resultado: **vende-se mais vaga do que o alojamento comporta**, ninguém sabe ao certo quem pagou, a lista de presença sai impressa da planilha e, quando as inscrições abrem, todo mundo entra ao mesmo tempo. Ninguém fica sabendo se o formulário caiu.

## Solução

O **Pretix** controla:

- lotação por tipo de ingresso (adulto, criança, alojamento);
- status do pagamento de cada pedido;
- fila de espera quando as vagas acabam;
- check-in por QR code no dia do evento.

A plataforma em volta garante que ele fique no ar no pico da abertura e avisa no Telegram quando algo sai do normal.

## Visão geral

```mermaid
flowchart LR
  u([Inscritos]) -->|HTTPS| ip[IP fixo]
  ip --> lb[Network LB L4]
  subgraph gke[GKE Standard zonal · nós spot privados]
    lb --> tr[Traefik + cert-manager]
    tr --> px[Pretix]
    px --> pg[(CloudNativePG<br/>primário + réplica)]
    px --> vk[(Valkey)]
    tr --> gf[Grafana]
    tr --> ar[Argo CD]
    prom[Prometheus] --> am[Alertmanager]
    alloy[Alloy] --> loki[Loki]
  end
  pg -->|Workload Identity| gcs[(GCS backups)]
  am --> tg([Telegram])
  am -. Watchdog .-> hc([dead man's switch externo])
  git[(GitHub)] -->|pull| ar
```

São três camadas de Terraform (`bootstrap`, `infra`, `platform`). Depois, o Argo CD aplica tudo o que está em `gitops/`. Ninguém roda `kubectl apply` à mão no caminho normal.

## Como está dividido

| Pasta                          | O que tem                                                                                                                           |
|--------------------------------|-------------------------------------------------------------------------------------------------------------------------------------|
| `terraform/bootstrap`          | APIs, bucket do state (adotado com `import`), alerta de orçamento, chave do Sealed Secrets                                          |
| `terraform/infra`              | VPC, Cloud NAT, IP fixo do LB, GKE, node pool spot, service account dos nós, bucket de backup                                       |
| `terraform/platform`           | Chave do Sealed Secrets no cluster, Argo CD e a Application raiz                                                                    |
| `gitops/apps`                  | Chart com as Applications do Argo CD (app-of-apps) e a rota HTTPS do Argo CD                                                        |
| `gitops/plataforma`            | Valores e manifests de cada componente: Traefik, cert-manager, emissores, Sealed Secrets, CloudNativePG, plugin de backup e Mailpit |
| `gitops/plataforma/namespaces` | Namespaces com o nível de Pod Security e as regras de rede (NetworkPolicy) de cada um                                               |
| `.github/workflows`            | CI de validação: Terraform, Trivy, gitleaks, schema dos manifests e alertas                                                         |
| `gitops/aplicacao/pretix`      | Chart próprio do Pretix: banco `pretix-db`, backup no GCS, Valkey e rota HTTPS                                                      |
| `gitops/observabilidade`       | Valores do kube-prometheus-stack, Loki e Alloy; chart próprio com coletas, alertas, painel "Inscrições" e rota do Grafana           |
| `docs/decisions`               | Uma decisão por arquivo: contexto, escolha, alternativas e consequências                                                            |

## Principais decisões

| Decisão                                                                                                             | Motivo                                                                                                                                        |
|---------------------------------------------------------------------------------------------------------------------|-----------------------------------------------------------------------------------------------------------------------------------------------|
| GKE Standard **zonal** com nós **spot**                                                                             | A taxa de gestão do cluster zonal entra no free tier; spot custa de 60% a 90% menos ([0001](docs/decisions/0001-gke-standard-zonal-spot.md))  |
| Terraform em 3 camadas, state no GCS                                                                                | O `make down` destrói cluster e rede, mas mantém o state e a chave ([0002](docs/decisions/0002-terraform-em-camadas.md))                      |
| Nós privados, Cloud NAT, **Network LB com IP fixo** e Traefik                                                       | Uma entrada só, TLS com cert-manager; o ingress-nginx foi aposentado em março de 2026 ([0003](docs/decisions/0003-rede-privada-nat-lb.md))    |
| Control plane pelo **endpoint DNS com IAM**                                                                         | Sem allowlist de IP que trava quando o IP de casa muda ([0004](docs/decisions/0004-acesso-ao-control-plane.md))                               |
| Chave do Sealed Secrets gerada pelo Terraform                                                                       | O cluster recriado continua abrindo os segredos do Git ([0005](docs/decisions/0005-chave-do-sealed-secrets.md))                               |
| Workload Identity direto na ServiceAccount do banco                                                                 | Backup no GCS sem chave JSON ([0006](docs/decisions/0006-workload-identity-backup.md))                                                        |
| Argo CD (pull) no lugar de pipeline (push)                                                                          | A credencial não sai do cluster e o drift é corrigido sozinho ([0007](docs/decisions/0007-gitops-argo-cd.md))                                 |
| Grafana, Prometheus e Loki; SigNoz, Velero e Vault de fora                                                          | Uma interface só, cabe no trial, tudo open source ([0008](docs/decisions/0008-stack-open-source.md))                                          |
| Escopo enxuto: sem Kyverno, traces, Uptime Kuma e e-mail; PIX nativo do Pretix                                      | Menos peças para manter no prazo; o PIX manual já resolve overbooking e "quem pagou?" ([0009](docs/decisions/0009-escopo-simplificado.md))    |
| Namespaces por tipo: `services`, `databases`, `applications`, `observability`                                       | Filtro e regra (NetworkPolicy, Pod Security) por tipo; senha do banco selada em 2 cópias ([0010](docs/decisions/0010-namespaces-por-tipo.md)) |
| Pretix em 1 pod com a imagem oficial                                                                                | Web e worker precisam da mesma `/data`; NFS custaria mais que o cluster ([0011](docs/decisions/0011-pretix-em-um-pod.md))                     |
| Métricas do Pretix pelo Traefik, logs pela API, Watchdog no healthchecks.io                                         | Sem `hostPath` nem `/metrics` com senha; um alerta externo vigia o monitoramento ([0012](docs/decisions/0012-observabilidade-enxuta.md))      |
| E-mail do Pretix para o Mailpit (servidor de teste)                                                                 | Fluxo de confirmação visível na demonstração, sem conta externa ([0013](docs/decisions/0013-email-de-teste-mailpit.md))                       |
| Nós desligados das 22h00 às 06h30 (Scheduler + Workflow)                                                            | Cerca de 35% a menos no custo dos nós, sem destruir o cluster ([0014](docs/decisions/0014-desligamento-noturno.md))                           |
| Pod Security `restricted` (Pretix em `baseline`), entrada negada por padrão, saída do Pretix fechada, CI só leitura | Pod invadido não alcança o resto; nada quebrado chega à `main` ([0015](docs/decisions/0015-pod-security-networkpolicy-ci.md))                 |

## Versões

| Peça                       | Versão              | Observação                           |
|----------------------------|---------------------|--------------------------------------|
| Terraform                  | 1.17 ou mais novo   |                                      |
| Provider google            | ~> 8.12             |                                      |
| Provider helm / kubernetes | ~> 3.3 / ~> 3.6     |                                      |
| GKE                        | canal REGULAR       | O GKE escolhe e atualiza a versão    |
| Chart do Argo CD           | argo-cd 10.20.12    | Instala o Argo CD v3.6.6             |
| Traefik                    | chart 43.3.0        | Traefik v3.8.2                       |
| cert-manager               | v1.21.3             |                                      |
| Sealed Secrets             | chart 2.22.0        | Controller 0.41.2, igual ao kubeseal |
| CloudNativePG              | chart 0.30.0        | Operador 1.31.0                      |
| Plugin Barman Cloud        | chart 0.9.0         | v0.16.0 (backup no GCS)              |
| Pretix                     | imagem 2026.10.1    | `pretix/standalone`                  |
| Valkey                     | imagem 9.2.2-alpine |                                      |
| kube-prometheus-stack      | chart 96.5.0        | Alertmanager v0.35.1, Grafana 13.4   |
| Loki                       | chart 22.3.0        | Loki 3.7.11 (`grafana-community`)    |
| Alloy                      | chart 1.17.0        | Alloy v1.23.0                        |
| Mailpit                    | imagem v1.35.1      | E-mail de teste                      |

## Etapas

- [x] Etapa 1: Terraform em camadas (bootstrap, infra, platform), aplicado no GCP (guia arquivo por arquivo em [docs/01-etapa-1-terraform.md](docs/01-etapa-1-terraform.md))
- [x] Etapa 2: plataforma no GitOps (Traefik com o IP fixo, cert-manager, Sealed Secrets), aplicada; Argo CD em `https://argocd.meu-retiro.duckdns.org` (guia em [docs/02-etapa-2-plataforma.md](docs/02-etapa-2-plataforma.md))
- [x] Etapa 3: Pretix (PIX pelo meio de pagamento "Transferência bancária"), CloudNativePG com backup no GCS e Valkey, em namespaces por tipo, aplicada (guia em [docs/03-etapa-3-aplicacao.md](docs/03-etapa-3-aplicacao.md))
- [x] Etapa 4: observabilidade (métricas, logs e alertas no Telegram, com `Watchdog` para um dead man's switch externo), aplicada; Grafana em `https://grafana.meu-retiro.duckdns.org` (guia em [docs/04-etapa-4-observabilidade.md](docs/04-etapa-4-observabilidade.md))
- [ ] Etapa 5: segurança (Pod Security Admission e NetworkPolicy) e CI de validação: escrita e validada, **não aplicada** (guia em [docs/05-etapa-5-seguranca.md](docs/05-etapa-5-seguranca.md))
- [ ] Etapa 6: teste de carga (k6), experimentos de falha e fechamento

## Como rodar

Requisitos: `gcloud`, `terraform` 1.17+, `kubectl`, `kubeseal` e `make`.

```bash
cp config.mk.example config.mk   # projeto, conta de faturamento, domínio, repositório
make gcp-login                   # gcloud + Application Default Credentials
make up                          # state-bucket -> bootstrap -> infra -> creds -> platform
make ip                          # IP fixo do Load Balancer: aponte o DuckDNS para ele
make down                        # destrói cluster e rede sem deixar recursos órfãos (o bootstrap fica)
```

Os nós desligam sozinhos às 22h00 e religam às 06h30, horário de Brasília ([0014](docs/decisions/0014-desligamento-noturno.md)). Fora do horário:

```bash
make nos-ligar      # liga agora (uns 5 minutos até os pods voltarem)
make nos-desligar   # desliga agora
```

O check do healthchecks.io precisa estar no modo **Cron**, para não avisar "cluster caiu" toda noite:
- em *Edit* → *Schedule* → **Cron**, use a expressão `* 7-21 * * *`;
- fuso **America/Sao_Paulo**;
- tolerância (*grace time*) de **5 minutos**.

Qualidade, offline e sem GCP:

```bash
make validate   # fmt, init sem backend e validate nas três camadas
make lint       # tflint com o ruleset do Google
make scan       # Trivy no código próprio; exceções justificadas em .trivyignore.yaml
```

## Status do que foi feito

| Peça                  | Status                                                                                                                     |
|-----------------------|----------------------------------------------------------------------------------------------------------------------------|
| `terraform/bootstrap` | aplicado: bucket do state, APIs, orçamento e chave do Sealed Secrets                                                       |
| `terraform/infra`     | aplicado: VPC, NAT, IP `35.232.211.2`, cluster `igreja` (1.36.6), 3 nós spot e bucket de backup                            |
| `terraform/platform`  | aplicado: Argo CD v3.6.6 e Application `root`                                                                              |
| `gitops/` (Etapa 2)   | aplicado: Traefik, cert-manager, Sealed Secrets; HTTPS válido no Argo CD                                                   |
| `gitops/` (Etapa 3)   | aplicado: Pretix com banco em 2 instâncias, primeiro backup no GCS concluído                                               |
| `gitops/` (Etapa 4)   | aplicado: Prometheus, Alertmanager (Telegram e Watchdog), Grafana, Loki, Alloy, Mailpit e desligamento noturno             |
| Etapa 5               | escrita e validada (dry-run de Pod Security e das políticas no cluster, passos do CI rodados localmente); **não aplicada** |

## Experimentos

Planejados para a Etapa 6; nenhum foi executado ainda.

| Experimento                                                     | Status        |
|-----------------------------------------------------------------|---------------|
| Pico na abertura das inscrições (k6)                            | não executado |
| Perda de um nó spot (failover do CNPG, PDB, alerta no Telegram) | não executado |
| Drift e self-heal do Argo CD                                    | não executado |
| Restauração do banco a partir do backup no GCS                  | não executado |
| `make down` seguido de `make up` com os mesmos SealedSecrets    | não executado |

## Custo

Estimativa, **nada foi cobrado ainda**: cerca de US$ 60 a 70 por mês com 3 nós `e2-standard-2` spot, discos, Load Balancer e Cloud NAT. A taxa do cluster zonal é coberta pelo free tier do GKE. Nos dias de teste o gasto fica em poucos dólares, coberto pelo crédito do trial. O alerta de orçamento (`terraform/bootstrap/budget.tf`) avisa por e-mail em 25%, 50% e 90% do gasto e em 100% do gasto previsto.

## Licença

MIT. Veja [LICENSE](LICENSE).

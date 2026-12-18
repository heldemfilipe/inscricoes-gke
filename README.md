# inscricoes-gke

Inscrições de retiros e congressos de igreja com [Pretix](https://pretix.eu) (open source) num cluster GKE criado em camadas com Terraform, entregue por GitOps (Argo CD) e observado com uma stack 100% open source: Prometheus, Grafana e Loki, com alertas no Telegram.

> **Status:** projeto completo, aplicado e testado no GCP em dezembro de 2026, com carga, falhas e restauração medidas ([docs/06-etapa-6-testes.md](docs/06-etapa-6-testes.md)). Não há ambiente público no ar: para ter o seu, siga [Como criar o seu](#como-criar-o-seu).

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
  u([Inscritos]) -->|"HTTPS (DuckDNS)"| ip[IP fixo]
  ip --> lb[Network LB L4]
  subgraph gke[GKE Standard zonal · 3 a 4 nós spot privados]
    subgraph services
      tr[Traefik]
      cm[cert-manager]
      ss[Sealed Secrets]
      mp[Mailpit]
    end
    subgraph applications
      px[Pretix]
    end
    subgraph databases
      pg[(PostgreSQL CNPG<br/>primário + réplica)]
      vk[(Valkey)]
    end
    subgraph observability
      prom[Prometheus] --> am[Alertmanager]
      gf[Grafana]
      alloy[Alloy] --> loki[Loki]
    end
    subgraph argocd
      ar[Argo CD]
    end
  end
  lb --> tr
  tr --> px & gf & ar
  px --> pg & vk
  px -->|e-mail| mp
  prom -. métricas .-> tr & pg
  gf --> prom & loki
  pg -->|"WAL e base (Workload Identity)"| gcs[(GCS backups)]
  am -->|via Cloud NAT| tg([Telegram])
  am -. Watchdog .-> hc([healthchecks.io])
  cm -. HTTP-01 .-> le([Let's Encrypt])
  git[(GitHub)] -->|pull| ar
  sch[Cloud Scheduler<br/>+ Workflows] -. 22h00 / 06h30 .-> gke
```

São três camadas de Terraform (`bootstrap`, `infra`, `platform`). Depois, o Argo CD aplica tudo o que está em `gitops/`, em ondas:
1. namespaces e NetworkPolicies;
2. operadores (Sealed Secrets, cert-manager, Traefik, CloudNativePG, kube-prometheus-stack);
3. o que usa os CRDs deles (emissores, backup, Loki, Alloy, Mailpit, alertas e painéis);
4. o Pretix.

Ninguém roda `kubectl apply` à mão no caminho normal.

- **Entrada:** só o Load Balancer, com IP fixo. Os nós não têm IP público e saem para a internet pelo Cloud NAT.
- **Namespaces por tipo:** `services`, `databases`, `applications` e `observability`. Cada um tem o seu nível de Pod Security e as suas regras de rede.

## Como está dividido

| Pasta                          | O que tem                                                                                                                                                 |
|--------------------------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------|
| `terraform/bootstrap`          | APIs, bucket do state (adotado com `import`), alerta de orçamento, chave do Sealed Secrets                                                                |
| `terraform/infra`              | VPC, Cloud NAT, IP fixo do LB, GKE, node pool spot, service account dos nós, bucket de backup, desligamento noturno                                       |
| `terraform/platform`           | Chave do Sealed Secrets no cluster, Argo CD e a Application raiz                                                                                          |
| `gitops/apps`                  | Chart com as Applications do Argo CD (app-of-apps), as versões de todos os charts e a rota HTTPS do Argo CD                                               |
| `gitops/plataforma`            | Valores e manifests de cada componente: Traefik, cert-manager, emissores, Sealed Secrets, CloudNativePG, plugin de backup e Mailpit                       |
| `gitops/plataforma/namespaces` | Namespaces com o nível de Pod Security e as 25 regras de rede (NetworkPolicy)                                                                             |
| `gitops/aplicacao/pretix`      | Chart próprio do Pretix: banco `pretix-db`, backup no GCS, Valkey e rota HTTPS                                                                            |
| `gitops/observabilidade`       | Valores do kube-prometheus-stack, Loki e Alloy; chart próprio com coletas, as 10 regras de alerta, os painéis (JSON em `dashboards/`) e a rota do Grafana |
| `testes`                       | Evento de teste por script, teste de carga (k6) e o banco do teste de restauração                                                                         |
| `scripts`                      | `renderiza-apps.py`: renderiza o que o Argo CD aplicaria, a partir das próprias Applications (`make render`, usado no CI)                                 |
| `.github/workflows`            | CI de validação: Terraform, Trivy, gitleaks, schema dos manifests e alertas                                                                               |
| `docs`                         | Um guia por etapa (`01` a `06`) e, em `decisions/`, uma decisão por arquivo: contexto, escolha, alternativas e consequências                              |

## Principais decisões

| Decisão                                                                                                             | Motivo                                                                                                                                                   |
|---------------------------------------------------------------------------------------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------------|
| GKE Standard **zonal** com nós **spot**                                                                             | A taxa de gestão do cluster zonal entra no free tier; spot custa de 60% a 90% menos ([0001](docs/decisions/0001-gke-standard-zonal-spot.md))             |
| Terraform em 3 camadas, state no GCS                                                                                | O `make down` destrói cluster e rede, mas mantém o state e a chave ([0002](docs/decisions/0002-terraform-em-camadas.md))                                 |
| Nós privados, Cloud NAT, **Network LB com IP fixo** e Traefik                                                       | Uma entrada só, TLS com cert-manager; o ingress-nginx foi aposentado em março de 2026 ([0003](docs/decisions/0003-rede-privada-nat-lb.md))               |
| Control plane pelo **endpoint DNS com IAM**                                                                         | Sem allowlist de IP que trava quando o IP de casa muda ([0004](docs/decisions/0004-acesso-ao-control-plane.md))                                          |
| Chave do Sealed Secrets gerada pelo Terraform                                                                       | O cluster recriado continua abrindo os segredos do Git ([0005](docs/decisions/0005-chave-do-sealed-secrets.md))                                          |
| Workload Identity direto na ServiceAccount do banco                                                                 | Backup no GCS sem chave JSON ([0006](docs/decisions/0006-workload-identity-backup.md))                                                                   |
| Argo CD (pull) no lugar de pipeline (push)                                                                          | A credencial não sai do cluster e o drift é corrigido sozinho ([0007](docs/decisions/0007-gitops-argo-cd.md))                                            |
| Grafana, Prometheus e Loki; SigNoz, Velero e Vault de fora                                                          | Uma interface só, cabe no trial, tudo open source ([0008](docs/decisions/0008-stack-open-source.md))                                                     |
| Escopo enxuto: sem Kyverno, traces e Uptime Kuma; alertas só no Telegram; PIX nativo do Pretix                      | Menos peças para manter no prazo; o PIX manual já resolve overbooking e "quem pagou?" ([0009](docs/decisions/0009-escopo-simplificado.md))               |
| Namespaces por tipo: `services`, `databases`, `applications`, `observability`                                       | Filtro e regra (NetworkPolicy, Pod Security) por tipo; senha do banco selada em 2 cópias ([0010](docs/decisions/0010-namespaces-por-tipo.md))            |
| Pretix em 1 pod com a imagem oficial                                                                                | Web e worker precisam da mesma `/data`; NFS custaria mais que o cluster ([0011](docs/decisions/0011-pretix-em-um-pod.md))                                |
| Métricas do Pretix pelo Traefik, logs pela API, Watchdog no healthchecks.io                                         | Sem `hostPath` nem `/metrics` com senha; um alerta externo vigia o monitoramento ([0012](docs/decisions/0012-observabilidade-enxuta.md))                 |
| E-mail do Pretix para o Mailpit (servidor de teste)                                                                 | Fluxo de confirmação visível na demonstração, sem conta externa ([0013](docs/decisions/0013-email-de-teste-mailpit.md))                                  |
| Nós desligados das 22h00 às 06h30 (Scheduler + Workflow)                                                            | Cerca de 35% a menos no custo dos nós, sem destruir o cluster ([0014](docs/decisions/0014-desligamento-noturno.md))                                      |
| Pod Security `restricted` (Pretix em `baseline`), entrada negada por padrão, saída do Pretix fechada, CI só leitura | Pod invadido não alcança o resto; nada quebrado chega à `main` ([0015](docs/decisions/0015-pod-security-networkpolicy-ci.md))                            |
| Carga, falhas e restauração medidas no cluster de verdade, com o site sob carga                                     | Limite conhecido (~10 req/s), queda medida de cada falha, alertas corrigidos pelo que aconteceu ([0016](docs/decisions/0016-testes-de-carga-e-falha.md)) |
| **Em produção** (proposta): desenho por porte, banco no Cloud SQL, painéis atrás de IAP                             | O que este laboratório cortou por custo, o risco de cada corte e quando rever ([0017](docs/decisions/0017-arquitetura-para-producao.md))                 |

## Versões

| Peça                       | Versão              | Observação                                             |
|----------------------------|---------------------|--------------------------------------------------------|
| Terraform                  | 1.17 ou mais novo   |                                                        |
| Provider google            | ~> 8.12             |                                                        |
| Provider helm / kubernetes | ~> 3.3 / ~> 3.6     |                                                        |
| GKE                        | canal REGULAR       | O GKE escolhe e atualiza a versão                      |
| Chart do Argo CD           | argo-cd 10.20.12    | Instala o Argo CD v3.6.6                               |
| Traefik                    | chart 43.3.0        | Traefik v3.8.2                                         |
| cert-manager               | v1.21.3             |                                                        |
| Sealed Secrets             | chart 2.22.0        | Controller 0.41.2, igual ao kubeseal                   |
| CloudNativePG              | chart 0.30.0        | Operador 1.31.0, PostgreSQL 19.0                       |
| Plugin Barman Cloud        | chart 0.9.0         | v0.16.0 (backup no GCS)                                |
| Pretix                     | imagem 2026.10.1    | `pretix/standalone`                                    |
| Valkey                     | imagem 9.2.2-alpine |                                                        |
| kube-prometheus-stack      | chart 96.5.0        | Prometheus v3.17.0, Alertmanager v0.35.1, Grafana 13.4 |
| Loki                       | chart 22.3.0        | Loki 3.7.11 (`grafana-community`)                      |
| Alloy                      | chart 1.17.0        | Alloy v1.23.0                                          |
| Mailpit                    | imagem v1.35.1      | E-mail de teste                                        |

## Etapas

- [x] Etapa 1: Terraform em camadas (`bootstrap`, `infra`, `platform`), com guia arquivo por arquivo em [docs/01-etapa-1-terraform.md](docs/01-etapa-1-terraform.md)
- [x] Etapa 2: plataforma no GitOps (Traefik com o IP fixo, cert-manager, Sealed Secrets); Argo CD em `https://argocd.<seu-domínio>` (guia em [docs/02-etapa-2-plataforma.md](docs/02-etapa-2-plataforma.md))
- [x] Etapa 3: Pretix (PIX pelo meio de pagamento "Transferência bancária"), CloudNativePG com backup no GCS e Valkey, em namespaces por tipo; site em `https://inscricoes.<seu-domínio>` (guia em [docs/03-etapa-3-aplicacao.md](docs/03-etapa-3-aplicacao.md))
- [x] Etapa 4: observabilidade (métricas, logs e alertas no Telegram, com `Watchdog` para um dead man's switch externo); Grafana em `https://grafana.<seu-domínio>` (guia em [docs/04-etapa-4-observabilidade.md](docs/04-etapa-4-observabilidade.md))
- [x] Etapa 5: segurança (Pod Security Admission e NetworkPolicy) e CI de validação (guia em [docs/05-etapa-5-seguranca.md](docs/05-etapa-5-seguranca.md))
- [x] Etapa 6: teste de carga (k6), experimentos de falha e restauração do backup, rodados no cluster; alertas e reservas de CPU corrigidos pelo resultado (guia em [docs/06-etapa-6-testes.md](docs/06-etapa-6-testes.md))

## Como criar o seu

**Ferramentas:** `gcloud`, `terraform` 1.17+, `kubectl`, `kubeseal`, `helm`, `python`, `openssl` e `make`, num shell `bash` (no Windows, o Git Bash). Para o teste de carga, o `k6`.

**Contas:**
- um projeto no GCP com faturamento ativo ([console.cloud.google.com](https://console.cloud.google.com));
- um subdomínio no [DuckDNS](https://www.duckdns.org), ou um domínio seu;
- um bot do Telegram, criado no [@BotFather](https://t.me/BotFather), e um canal para os alertas, com o bot como administrador;
- um check no [healthchecks.io](https://healthchecks.io), que avisa se o monitoramento parar.

> **Isto gera custo** enquanto estiver ligado. Veja [Custo](#custo) e use o `make down` quando terminar.

### 1. Faça um fork e configure

O Argo CD aplica o que está no Git, e os seus segredos vão para lá selados. Por isso, use um fork, que precisa ser público: o projeto não configura credencial para repositório privado.

```bash
git clone https://github.com/SEU_USUARIO/inscricoes-gke.git
cd inscricoes-gke
cp config.mk.example config.mk   # preencha projeto, faturamento, domínio e a URL do seu fork
make gcp-login                   # gcloud + Application Default Credentials
```

### 2. Gere os seus segredos

Os SealedSecrets deste repositório só abrem com a chave do ambiente original. Crie a sua chave, apague os arquivos antigos e sele os seus:

```bash
make state-bucket bootstrap      # bucket do state, APIs, orçamento e a chave do Sealed Secrets

git rm gitops/aplicacao/pretix/templates/senha-db-*.yaml
git rm gitops/observabilidade/alertas-e-paineis/templates/senha-grafana.yaml
git rm gitops/observabilidade/alertas-e-paineis/templates/segredos-alertmanager.yaml

make seal-db                     # senha do banco do Pretix (2 SealedSecrets)
make seal-grafana                # senha do admin do Grafana
make seal-alertas                # pede o token e o chat do Telegram e a URL do healthchecks.io

git add gitops
git commit -m "chore(segredos): segredos do meu ambiente"
git push
```

O push precisa chegar à `main` do fork, que é a branch que o Argo CD acompanha.

### 3. Suba tudo

```bash
make up                          # state-bucket -> bootstrap -> infra -> creds -> platform
make ip                          # IP fixo do Load Balancer
```

Aponte o DuckDNS para esse IP. Os certificados HTTPS só são emitidos depois disso. Suba durante o dia: os nós desligam às 22h00 e religam às 06h30, horário de Brasília ([0014](docs/decisions/0014-desligamento-noturno.md)). Acompanhe com:

```bash
kubectl -n argocd get applications   # todas devem chegar a Synced e Healthy
```

### 4. Acesse

| O quê                 | Endereço                                     | Login                                                 |
|-----------------------|----------------------------------------------|-------------------------------------------------------|
| Site de inscrições    | `https://inscricoes.<seu-domínio>`           | Aberto ao público                                     |
| Painel do Pretix      | `https://inscricoes.<seu-domínio>/control/`  | `admin@localhost`, senha `admin`                      |
| Grafana               | `https://grafana.<seu-domínio>`              | `admin`, com a senha gerada no passo 2                |
| Argo CD               | `https://argocd.<seu-domínio>`               | Leitura sem login                                     |

> **Troque a senha do admin do Pretix assim que ele subir.** Ela é a padrão da imagem, e o painel fica na internet.

Para ler a senha do Grafana:

```bash
kubectl -n observability get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d
```

Grafana e Argo CD ficam públicos por ser um laboratório. Para uso real, leia antes a decisão [0017](docs/decisions/0017-arquitetura-para-producao.md).

### 5. Destrua quando terminar

```bash
make down                        # destrói cluster, rede e backups (o bootstrap fica)
```

### Testes e operação

Testes da Etapa 6 ([docs/06-etapa-6-testes.md](docs/06-etapa-6-testes.md)):

```bash
make evento-teste   # cria o evento /igreja-teste/retiro-2027/ (300 vagas, PIX fictício)
make carga          # k6, até 100 usuários por 8 min: derruba o site de propósito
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
make render     # o que o Argo CD aplicaria, em .render/ (precisa só do helm)
```

## Experimentos

Rodados na Etapa 6, em 17/12/2026, com o site sob carga ([docs/06-etapa-6-testes.md](docs/06-etapa-6-testes.md)).

| Experimento                                                  | Resultado                                                                                            |
|--------------------------------------------------------------|------------------------------------------------------------------------------------------------------|
| Pico na abertura das inscrições (k6, 100 usuários)           | **Não aguentou**: 46% de falhas; limite em ~10 requisições/s (30 a 40 usuários)                      |
| Matar o primário do banco                                    | ~10 s de erro; réplica promovida e 2 de 2 instâncias em 30 s                                         |
| Perder o nó do primário e do Prometheus                      | ~30 s de erro; tudo de volta em 146 s; Watchdog não precisou avisar (Prometheus fora menos de 2 min) |
| Perder o nó do Pretix                                        | **253 s fora**; `PretixForaDoAr` avisou no Telegram em 3 min 25 s                                    |
| Restauração do banco a partir do backup no GCS               | Banco novo em 114 s, com os mesmos dados do original, até o que veio só dos WALs                     |
| Drift e self-heal do Argo CD                                 | não executado                                                                                        |
| `make down`                                                  | Executado em 18/12/2026: parou no Workflow protegido, corrigido depois; a correção não foi testada   |
| `make up` de novo, com os mesmos SealedSecrets               | não executado                                                                                        |

## Custo

Estimativa: cerca de US$ 60 a 70 por mês com 3 nós `e2-standard-2` spot, discos, Load Balancer e Cloud NAT. A taxa do cluster zonal é coberta pelo free tier do GKE. Confira os preços atuais da sua região antes de subir. O alerta de orçamento (`terraform/bootstrap/budget.tf`) avisa por e-mail em 25%, 50% e 90% do gasto e em 100% do gasto previsto.

## Licença

MIT. Veja [LICENSE](LICENSE).

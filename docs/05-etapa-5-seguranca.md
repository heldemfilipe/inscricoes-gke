# 05 - Etapa 5: segurança dentro do cluster e CI, arquivo por arquivo

Até aqui, a segurança estava na borda:
- só o Traefik exposto, com TLS;
- segredos selados;
- nós privados;
- backup sem chave JSON.

Esta etapa fecha o lado de dentro e o caminho até a `main`. Ela responde três perguntas:
- **um pod pode pedir privilégio no nó?** Não: o Pod Security recusa.
- **um pod invadido alcança o resto?** Não: as NetworkPolicies só deixam passar o necessário.
- **algo quebrado chega à `main`?** O CI valida cada PR antes do merge.

A decisão completa está no [ADR 0015](decisions/0015-pod-security-networkpolicy-ci.md).

## Pod Security por namespace

| Namespace             | Nível        | Quem mora lá                                      |
|-----------------------|--------------|---------------------------------------------------|
| `services`            | `restricted` | Traefik, cert-manager, Sealed Secrets, Mailpit    |
| `databases`           | `restricted` | CNPG (operador e banco), plugin de backup, Valkey |
| `observability`       | `restricted` | Prometheus, Alertmanager, Grafana, Loki, Alloy    |
| `argocd`              | `restricted` | Argo CD                                           |
| `applications`        | `baseline`   | Pretix (a imagem oficial roda como root)          |
| `observability-nodes` | `privileged` | Só o node-exporter, que lê o nó                   |

Os três níveis:
- **`restricted`:** sem root, sem escalada de privilégio, capabilities zeradas e seccomp.
- **`baseline`:** bloqueia o perigoso (contêiner privileged, rede do host, `hostPath`), mas aceita root.
- **`privileged`:** sem restrição.

Cada namespace tem três labels:
- **`enforce`:** recusa o pod que viola o nível;
- **`audit`:** registra a violação no log de auditoria;
- **`warn`:** avisa quem aplica.

No `applications`, `audit` e `warn` ficam em `restricted` e mostram o que falta para o Pretix chegar lá.

## Regras de rede

```mermaid
flowchart LR
  internet([internet]) -->|8000, 8443| tr[Traefik<br/>services]
  tr --> px[Pretix<br/>applications]
  tr --> gf[Grafana<br/>observability]
  px -->|5432| db[(pretix-db<br/>databases)]
  px -->|6379| vk[Valkey<br/>databases]
  px -->|1025| mp[Mailpit<br/>services]
  px -->|53| dns[DNS<br/>kube-system]
  prom[Prometheus<br/>observability] -.->|métricas| tr & db
  kc[konnectivity<br/>kube-system] -.->|webhooks| db & tr & prom
```

| Política                   | Onde                                             | Libera                                                                                             |
|----------------------------|--------------------------------------------------|----------------------------------------------------------------------------------------------------|
| `negar-entrada`            | applications, databases, services, observability | Nada: é o padrão, tudo que não for liberado abaixo é recusado                                      |
| `permitir-mesmo-namespace` | os 4                                             | Pods do mesmo namespace (réplica e primário do banco, Grafana e Prometheus...)                     |
| `permitir-control-plane`   | os 4                                             | O `kube-system`: o control plane chega aos webhooks e ao proxy da API pelos agentes `konnectivity` |
| `permitir-prometheus`      | applications, databases, services                | O Prometheus, para coletar métricas                                                                |
| `permitir-traefik`         | applications, observability                      | O Traefik, que entrega o site e o desafio HTTP-01 do certificado                                   |
| `permitir-pretix`          | databases (5432, 6379), services (Mailpit, 1025) | O Pretix, só nas portas do banco, do Valkey e do Mailpit                                           |
| `permitir-internet`        | services (Traefik)                               | Qualquer IP, só nas portas 8000 (HTTP) e 8443 (HTTPS)                                              |
| `pretix-saida`             | applications (Pretix)                            | **Saída** do Pretix só para DNS, banco, Valkey e Mailpit. Sem internet                             |

**Por que a saída só é limitada no Pretix:** é o único componente que recebe dado de qualquer pessoa da internet, portanto o mais provável de ser invadido. Os outros precisam sair para destinos variados:
- API do Kubernetes;
- metadata server do GKE, para o Workload Identity;
- GCS, para o backup;
- Let's Encrypt, Telegram e grafana.com.

Fechar a saída deles daria muito mais chance de quebrar o backup ou o certificado do que proteção a mais.

**Dois detalhes do GKE que as regras precisam considerar:**
- **Control plane:** o GKE gerencia o control plane fora da rede do cluster. Ele chega aos pods pelos agentes `konnectivity`, no `kube-system`. Sem `permitir-control-plane`, os webhooks do CNPG, do cert-manager e do Prometheus Operator dariam timeout, e nenhum `apply` desses recursos passaria.
- **DNS:** o cluster usa NodeLocal DNSCache, um cache de DNS em cada nó (`node-local-dns`). A saída do Pretix libera a porta 53 tanto para ele quanto para o `kube-dns`.

## Arquivos

### `gitops/plataforma/namespaces/` (chart próprio, Application `namespaces`, onda -1)

| Arquivo                                  | O que faz                                                                                                                                     |
|------------------------------------------|-----------------------------------------------------------------------------------------------------------------------------------------------|
| `templates/namespaces.yaml`              | Os namespaces `applications`, `databases`, `observability` e `observability-nodes`, com os labels de Pod Security                             |
| `templates/politicas-comuns.yaml`        | `negar-entrada`, `permitir-mesmo-namespace`, `permitir-control-plane` e `permitir-prometheus`, repetidas por um laço do Helm nos 4 namespaces |
| `templates/politicas-applications.yaml`  | `permitir-traefik` e `pretix-saida`                                                                                                           |
| `templates/politicas-databases.yaml`     | `permitir-pretix`                                                                                                                             |
| `templates/politicas-services.yaml`      | `permitir-pretix` (Mailpit) e `permitir-internet` (Traefik)                                                                                   |
| `templates/politicas-observability.yaml` | `permitir-traefik` (Grafana)                                                                                                                  |

**Onda -1:** a Application `namespaces` sincroniza antes de todas, e todo pod já nasce com as regras valendo.

**`Prune=false,Delete=false` nos namespaces:** apagar a Application, ou tirar um namespace do arquivo, nunca apaga o namespace de verdade. Isso levaria junto banco, discos e segredos.

### Outros arquivos

| Arquivo                                                    | Mudança                                                                                                                                              |
|------------------------------------------------------------|------------------------------------------------------------------------------------------------------------------------------------------------------|
| `gitops/apps/templates/namespaces.yaml`                    | A Application `namespaces`, onda -1                                                                                                                  |
| `gitops/observabilidade/kube-prometheus-stack/values.yaml` | `prometheus-node-exporter.namespaceOverride: observability-nodes`                                                                                    |
| `terraform/platform/main.tf`                               | Labels `restricted` no `services` (que o Terraform cria) e no `argocd` (`kubernetes_labels`, que só acrescenta labels ao namespace criado pelo Helm) |
| `.github/workflows/validacao.yaml`                         | O CI (abaixo)                                                                                                                                        |

## CI de validação (`.github/workflows/validacao.yaml`)

Roda em cada PR e em cada push na `main`, em 4 jobs paralelos:

| Job            | O que roda                                                                                                                                                                                                                   |
|----------------|------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| **terraform**  | `make validate` (fmt e validate nas 3 camadas) e `make lint` (tflint com o ruleset do Google)                                                                                                                                |
| **seguranca**  | `make scan` (Trivy) e gitleaks em **todo o histórico**, não só no último commit                                                                                                                                              |
| **kubernetes** | `make render` (`scripts/renderiza-apps.py`): lê as Applications e roda o `helm template` como o Argo CD faria, com `helm lint` nos charts próprios; depois, `kubeconform -strict` contra os schemas do Kubernetes e dos CRDs |
| **alertas**    | `promtool check rules`, `amtool check-config`, as rotas (Watchdog para o healthchecks.io, alerta para o Telegram) e o render da mensagem do Telegram com um alerta de exemplo                                                |

**Princípios do CI:**
- **Só lê:** `permissions: contents: read`, sem credencial do GCP nem do cluster.
- **Não aplica nada:** quem aplica é o Argo CD, de dentro do cluster, e o Terraform, na máquina local.
- **Actions fixadas pelo commit** (SHA), não pela tag, porque uma tag pode ser movida para código malicioso.
- **Ferramentas baixadas dos releases oficiais, com checksum conferido.** A `trivy-action` ficou de fora: as tags dela foram adulteradas num ataque à cadeia de suprimentos em 2025.
- **Mesmos alvos do `make`** da máquina local: o que passa no CI passa no laptop, e vice-versa.

**O que o CI pega que o pre-commit não pega:**
- valor com nome errado nos charts de terceiros: os charts validam os valores com JSON Schema;
- campo desconhecido num manifest, como um erro de digitação;
- PromQL inválido;
- template do Telegram quebrado, que faria o alerta não ser entregue.

## Como foi validado (antes de aplicar)

| Checagem                                                                           | Resultado                                                                                                                  |
|------------------------------------------------------------------------------------|----------------------------------------------------------------------------------------------------------------------------|
| `kubectl label --dry-run=server` de cada nível em cada namespace                   | `restricted` passa em services, databases, argocd e observability (menos o node-exporter); `applications` só em `baseline` |
| `kubectl apply --dry-run=server` dos namespaces, das 18 políticas e da Application | Aceitos; o aviso sobre o node-exporter no `observability` é esperado: ele sai na mesma sincronização                       |
| Labels dos pods e DNS do cluster, lidos no cluster                                 | Seletores conferidos; o DNS passa pelo `node-local-dns`                                                                    |
| Webhooks do cluster                                                                | 3 (CNPG, cert-manager, Prometheus Operator), cobertos por `permitir-control-plane`                                         |
| Os passos do CI, rodados localmente com o script do próprio workflow               | kubeconform: 269 recursos válidos, 0 erros; promtool: 10 regras; amtool: config, rotas e mensagem OK                       |
| gitleaks no histórico inteiro                                                      | 54 commits, nada encontrado                                                                                                |
| `make validate`, `make lint`, `make scan`                                          | OK                                                                                                                         |

O teste local do CI achou um erro no próprio script: juntar os manifests com `cat` sem `---` grudava o último documento de um arquivo no primeiro do próximo.

## O que o teste no cluster mostrou

Aplicado em 17/12/2026. Testes rodados de dentro dos próprios pods:

| Teste                                                      | Esperado | Resultado                                     |
|------------------------------------------------------------|----------|-----------------------------------------------|
| Site, Grafana e Argo CD pela internet                      | passa    | 200 nos três                                  |
| Pretix → banco (5432), Valkey (6379) e Mailpit (1025)      | passa    | OK                                            |
| Pretix → internet (`https://example.com`)                  | barrado  | timeout: o DNS resolve, mas a conexão não sai |
| Pretix → Grafana                                           | barrado  | timeout                                       |
| Valkey (databases) → Pretix, Grafana e Mailpit             | barrado  | timeout nos três                              |
| Valkey → banco (mesmo namespace)                           | passa    | OK                                            |
| Webhooks do cert-manager, do CNPG e do Prometheus Operator | passa    | dry-run no servidor aceito nos três           |
| Coleta de métricas                                         | passa    | 25 alvos, 0 fora do ar                        |
| Backup contínuo do banco (WAL para o GCS)                  | passa    | `ContinuousArchiving: True`                   |
| CI no PR e na `main`                                       | verde    | os 4 jobs passaram nos dois                   |

O node-exporter ficou alguns segundos fora durante a troca de namespace: o Argo CD remove o antigo e cria o novo na mesma sincronização.

## Como aplicar

1. **Merge do PR.** O Argo CD aplica os namespaces e as políticas (onda -1), e o node-exporter muda de namespace.
2. **Labels do `services` e do `argocd`, pelo Terraform:**

```bash
make platform
```

3. **Confira os labels:**

```bash
kubectl get ns -L pod-security.kubernetes.io/enforce
```

4. **Confira se as regras deixam passar o que deve:**
   - o site e o Grafana abrem;
   - `kubectl -n argocd get applications`: tudo `Synced` e `Healthy`;
   - no Grafana, os painéis têm dados.
5. **Confira se as regras barram o que deve.** As duas tentativas abaixo precisam dar **timeout**:

```bash
# Um pod fora do applications tentando falar direto com o Pretix
kubectl -n observability exec deploy/kube-prometheus-stack-grafana -c grafana -- wget -T 3 -qO- http://pretix.applications.svc:80
# O Pretix tentando sair para a internet
kubectl -n applications exec deploy/pretix -c cron -- python -c "import urllib.request; urllib.request.urlopen('https://example.com', timeout=3)"
```

6. **Proteção da `main`, opcional, no GitHub:** em *Settings → Branches*, exija que os 4 jobs do `validacao` passem antes do merge.

# 01 - Etapa 1: Terraform, arquivo por arquivo

Este guia explica cada arquivo criado na Etapa 1: o que ele faz, por que existe e o que perguntar ou responder sobre ele. A ordem é a mesma em que as coisas acontecem no `make up`.

## Como as peças se encaixam

```mermaid
flowchart LR
  mk[make up] --> sb[state-bucket<br/>gcloud cria o bucket]
  sb --> bs[bootstrap<br/>APIs, orçamento, chave]
  bs --> inf[infra<br/>rede, GKE, IAM, IP, backup]
  inf --> cr[creds<br/>kubectl configurado]
  cr --> pl[platform<br/>Argo CD + root]
  pl --> git[(gitops/ no GitHub)]
```

Cada camada guarda o próprio state no mesmo bucket, em pastas (`prefix`) diferentes: `bootstrap/`, `infra/` e `platform/`. A camada seguinte lê os resultados (outputs) da anterior com `terraform_remote_state`.

## Arquivos da raiz

| Arquivo                   | Para que serve                                                                                             |
|---------------------------|------------------------------------------------------------------------------------------------------------|
| `Makefile`                | Atalhos: `make up`, `make down`, `make validate`, `make lint`, `make scan`, `make seal-cert`, `make creds` |
| `config.mk.example`       | Modelo das configurações locais. Você copia para `config.mk`, que fica fora do Git                         |
| `.gitignore`              | Impede que state, `.tfvars`, chaves, kubeconfig e `config.mk` entrem no Git                                |
| `.gitattributes`          | Força fim de linha LF, para o Makefile e os YAML funcionarem igual no Windows e no Linux                   |
| `.pre-commit-config.yaml` | Antes de cada commit roda `terraform fmt`, `validate`, `tflint` e o `gitleaks` (procura senhas no código)  |
| `.tflint.hcl`             | Configuração do tflint com as regras do Google (por exemplo, tipo de máquina inexistente)                  |
| `.trivyignore.yaml`       | Achados do Trivy aceitos de propósito, cada um com o motivo escrito                                        |
| `LICENSE`                 | MIT, igual aos outros projetos                                                                             |

### Makefile

O `config.mk` é lido no topo, e cada valor vira uma variável `TF_VAR_*`. O Terraform lê automaticamente qualquer variável de ambiente com esse prefixo, por isso não existe `.tfvars` no projeto: `PROJECT_ID` vira `TF_VAR_project_id`, `DOMAIN` vira `TF_VAR_domain` e assim por diante.

`TF_INIT` é o `terraform init` com o nome do bucket do state. O bloco `backend "gcs"` de cada camada não tem o nome do bucket, porque ele muda conforme o projeto. O nome entra aqui, no init (*partial backend configuration*).

Os alvos principais:

- **`gcp-login`**: faz login no gcloud e nas *Application Default Credentials*, que são as credenciais que o Terraform usa.
- **`state-bucket`**: cria o bucket do state com o gcloud, se ele ainda não existir.
- **`bootstrap`, `infra` e `platform`**: rodam `init` e `apply` em cada camada. O `apply` mostra o plano e pede `yes`.
- **`up`**: roda tudo na ordem e, no final, mostra o IP do Load Balancer.
- **`creds`**: configura o `kubectl` para o cluster.
- **`down`**: destrói na ordem certa. Ele faz três coisas:
  1. Apaga a Application `root`. O Argo CD então remove o que criou, inclusive o Load Balancer.
  2. Apaga os discos (PVCs) que sobraram.
  3. Destrói as camadas `platform` e `infra`.

  Sem os passos 1 e 2, o Load Balancer e os discos ficariam no GCP cobrando, e a rede nem poderia ser apagada. O bootstrap fica.
- **`validate`, `lint` e `scan`**: checagens offline, que não precisam do GCP.

## Camada bootstrap (`terraform/bootstrap`)

O que existe **antes** do cluster e continua existindo quando ele é destruído.

### `versions.tf`

- Fixa a versão do Terraform (1.17+) e dos providers: `google ~> 8.12` (aceita 8.12, 8.13..., mas não 9.0) e `tls`.
- Declara o `backend "gcs"` com `prefix = "bootstrap"`.
- No provider google, `user_project_override` e `billing_project` dizem ao Google qual projeto "paga" as chamadas da API de orçamento. Sem isso, a criação do orçamento dá erro de cota.

### `variables.tf`

As entradas da camada: ID do projeto, região, conta de faturamento e valor do orçamento.

### `main.tf`

- **`google_project_service`**: liga as APIs do Compute, GKE, IAM, Storage, Orçamentos, Logging e Monitoring. `disable_on_destroy = false` porque desligar uma API no destroy apagaria recursos de outras camadas.
- **`import` + `google_storage_bucket.tfstate`**: resolve o problema do ovo e da galinha. O Terraform precisa do bucket para guardar o state, mas o bucket seria criado pelo próprio Terraform. A saída: o `make state-bucket` cria o bucket com gcloud, e o bloco `import` faz o Terraform adotá-lo. A partir daí, o bucket é gerenciado pelo código.
- Configuração do bucket:
  - `uniform_bucket_level_access`: as permissões valem para o bucket inteiro, e não arquivo por arquivo.
  - `public_access_prevention = enforced`: impossível tornar o bucket público, nem por engano.
  - `versioning`: guarda as versões antigas do state, para desfazer um erro. A regra de ciclo de vida apaga as versões além das 10 mais recentes.
  - `prevent_destroy`: o Terraform se recusa a apagar este bucket.

### `budget.tf`

- **`google_billing_budget`**: um alerta de orçamento para o projeto. Avisa por e-mail em 25%, 50% e 90% do valor gasto e em 100% do valor **previsto**.
- **Importante:** ele **avisa, não bloqueia**. O GCP não tem teto de gasto.
- Sem `currency_code`, o alerta usa a moeda da conta de faturamento (no seu caso, reais).

### `sealed_secrets.tf`

- **O que é o Sealed Secrets:** você cifra um Secret com uma chave **pública**. O resultado (SealedSecret) pode ir para o Git público, porque só o controller, dentro do cluster, tem a chave **privada** para abrir.
- **O problema:** o controller gera uma chave nova toda vez que sobe pela primeira vez. Se eu destruo e recrio o cluster, a chave muda e os segredos do Git deixam de abrir.
- **A solução:** gerar a chave aqui, no bootstrap, que não é destruído. `tls_private_key` cria a chave RSA de 4096 bits, e `tls_self_signed_cert` cria o certificado (a parte pública), válido por 5 anos.
- **O custo:** a chave privada fica no state. Por isso o bucket do state é tão protegido.

### `outputs.tf`

- O nome do bucket do state.
- O certificado público, que o `make seal-cert` exporta para o kubeseal.
- A chave privada, marcada `sensitive`. O Terraform não a mostra na tela.

## Camada infra (`terraform/infra`)

Rede, cluster e permissões.

### `versions.tf`

O mesmo padrão do bootstrap, com `prefix = "infra"`. `default_labels` coloca as etiquetas `projeto` e `gerenciado` em todos os recursos, o que ajuda a filtrar custos no faturamento.

### `variables.tf`

Valores com padrão:

| Variável                         | Padrão                 | Por quê                                                                   |
|----------------------------------|------------------------|---------------------------------------------------------------------------|
| `zone`                           | `us-central1-a`        | Uma zona só: cluster zonal                                                |
| `machine_type`                   | `e2-standard-2`        | 2 vCPU e 8 GB por nó                                                      |
| `node_min`/`node_max`            | 3 / 4                  | 3 para tolerar perder um nó; 4 no máximo cabe no limite de vCPUs do trial |
| `authorized_networks`            | vazio                  | Nenhum IP liberado no endpoint por IP do control plane                    |
| `deletion_protection`            | `false`                | Laboratório: precisa poder destruir                                       |
| `db_namespace`/`db_cluster_name` | `pretix` / `pretix-db` | Quem recebe acesso ao bucket de backup                                    |

### `main.tf`

As etiquetas comuns e o `data "google_project"`, que busca o **número** do projeto. O número é usado na identidade do Workload Identity (em `backup.tf`).

### `network.tf`

- **VPC própria** (`auto_create_subnetworks = false`). A rede `default` do GCP já vem com regras de firewall amplas.
- **Subnet** `10.10.0.0/20` para os nós, com dois ranges secundários: `10.20.0.0/16` para os pods e `10.30.0.0/20` para os services. Isso é o modo **VPC-native**: cada pod tem um IP de verdade na rede.
- **`private_ip_google_access`**: nós sem IP público conseguem falar com as APIs do Google (por exemplo, o bucket de backup) por dentro.
- **Cloud Router + Cloud NAT**: dão aos nós **saída** para a internet (baixar imagens do Docker Hub, por exemplo) sem dar a eles IP público. A conexão só pode partir de dentro.
- **`google_compute_address.ingress`**: o **IP fixo** do Load Balancer. Na Etapa 2, o Traefik pede este IP, e o GKE cria o Load Balancer com ele. Por ser reservado, ele não muda quando o cluster é recriado, e o DuckDNS é configurado uma vez só.

### `iam.tf`

- **`google_service_account.nodes`**: a conta própria dos nós.
- **Por quê:** sem isso, o GKE usaria a conta padrão do Compute Engine, que é **Editor do projeto inteiro**. Qualquer pod que conseguisse usar a identidade do nó teria esse poder.
- **`roles/container.defaultNodeServiceAccount`**: o papel mínimo que o Google recomenda para nós do GKE. Ele só escreve logs e métricas.

### `gke.tf`

O cluster, em blocos:

| Bloco                                   | O que faz                                                                                          |
|-----------------------------------------|----------------------------------------------------------------------------------------------------|
| `location = var.zone`                   | Cluster **zonal**: a taxa de gestão entra no free tier                                             |
| `remove_default_node_pool`              | Apaga o pool padrão logo após criar; o pool de verdade é o `spot`, mais abaixo                     |
| `release_channel REGULAR`               | O Google atualiza o Kubernetes sozinho, com versões já testadas                                    |
| `ip_allocation_policy`                  | Liga os ranges secundários de pods e services da subnet                                            |
| `datapath_provider = ADVANCED_DATAPATH` | **Dataplane V2** (eBPF/Cilium): faz as NetworkPolicies funcionarem, sem instalar Calico            |
| `private_cluster_config`                | Nós **sem IP público**                                                                             |
| `control_plane_endpoints_config`        | Liga o **endpoint DNS** do control plane, que só aceita quem se autentica no Google (IAM)          |
| `master_authorized_networks_config`     | O endpoint por IP fica fechado (lista vazia)                                                       |
| `workload_identity_config`              | Liga o **Workload Identity**: pods recebem identidade do Google sem chave JSON                     |
| `addons_config`                         | Desliga o Ingress do Google (usamos Traefik) e mantém o HPA                                        |
| `logging_config`/`monitoring_config`    | Para o Google só vão logs e métricas do **sistema** do GKE. As apps usam a stack open source       |
| `security_posture_config BASIC`         | Auditoria básica e gratuita de configuração dos workloads                                          |
| `maintenance_policy`                    | Manutenção às 03:00 de Brasília                                                                    |
| `node_config` + `ignore_changes`        | O pool temporário também usa a conta própria, e não a padrão. Depois o Terraform ignora esse bloco |

O `validate` avisa que `remove_default_node_pool` está obsoleto a partir do GKE 1.36.4. Mantive porque funciona em qualquer versão. O cluster subiu na 1.36.6, então a simplificação é possível; fica para uma limpeza futura.

O node pool **`spot`**:

| Bloco                                   | O que faz                                                                                                           |
|-----------------------------------------|---------------------------------------------------------------------------------------------------------------------|
| `autoscaling` 3 a 4                     | O GKE adiciona um nó se faltar espaço e remove se sobrar. `location_policy = ANY` pega a capacidade spot disponível |
| `management`                            | Auto-repair (recria nó com defeito) e auto-upgrade                                                                  |
| `upgrade_settings`                      | Surge 0 e unavailable 1: atualiza um nó por vez, sem criar nó extra (que estouraria o limite do trial)              |
| `spot = true`                           | De 60% a 90% mais barato; o Google pode retomar o nó com 30 s de aviso                                              |
| `COS_CONTAINERD`                        | Sistema do Google feito para contêineres, mínimo e com atualização automática                                       |
| `workload_metadata_config GKE_METADATA` | Os pods não veem a identidade do nó, só a própria (Workload Identity)                                               |
| `shielded_instance_config`              | Secure Boot e verificação de integridade do boot                                                                    |
| `disable-legacy-endpoints`              | Desliga a API antiga de metadata, que era alvo comum de ataques                                                     |

### `backup.tf`

- **Bucket `<projeto>-pg-backups`**: privado, com acesso uniforme, e apaga backups com mais de 14 dias. `force_destroy = true` porque é laboratório: o destroy leva os backups junto.
- **`local.db_principal`**: a identidade do **ServiceAccount do Kubernetes** dos pods do banco (`namespace pretix`, `sa pretix-db`), no formato do Workload Identity Federation.
- **Duas permissões, só neste bucket**:
  - `storage.objectAdmin`: gravar e apagar arquivos de backup;
  - `storage.legacyBucketReader`: ler os dados do bucket.

  Nenhum outro pod do cluster tem acesso.

### `outputs.tf`

| Output                 | Para que                                                     |
|------------------------|--------------------------------------------------------------|
| `cluster_dns_endpoint` | A camada platform usa para falar com o cluster               |
| `ingress_ip`           | O IP que você coloca no DuckDNS (`make ip`)                  |
| `backup_bucket`        | Vai para os manifests do banco na Etapa 3                    |
| `get_credentials`      | O comando do `gcloud` que configura o kubectl (`make creds`) |

## Camada platform (`terraform/platform`)

O mínimo para o GitOps assumir.

### `versions.tf`

- Providers `helm` e `kubernetes`, conectados ao cluster pelo **endpoint DNS** com o token da sua sessão do gcloud (`google_client_config`).
- Não existe kubeconfig nem certificado guardado no projeto.

### `variables.tf`

Bucket do state, domínio, URL do repositório, branch que o Argo CD acompanha e versão do chart do Argo CD.

### `main.tf`

- **`terraform_remote_state`** (bootstrap e infra): lê a chave do Sealed Secrets, o endpoint, o IP e o bucket.
- **`kubernetes_secret_v1.sealed_secrets_key`**: coloca a chave do bootstrap no `kube-system` com a etiqueta `sealed-secrets-key=active`. Quando o controller subir (Etapa 2), ele encontra essa chave e a usa em vez de gerar outra.
- **`helm_release.argocd`**: instala o Argo CD pelo chart oficial, com os valores de `values/argocd.yaml`.
- **`helm_release.root`**: instala a Application **root** a partir de um chart local (`charts/root`).
  - Esse truque contorna uma limitação: o recurso `kubernetes_manifest` precisaria do CRD `Application` já no plan, e o CRD só existe depois que o Argo CD é instalado.
  - Ele passa para o Git os valores que só o Terraform conhece: domínio, IP e bucket.

### `values/argocd.yaml`

| Configuração                       | Por quê                                                                                         |
|------------------------------------|-------------------------------------------------------------------------------------------------|
| `server.insecure: true`            | O HTTPS termina no Traefik; do Traefik até o Argo CD o tráfego é interno                        |
| `users.anonymous.enabled`          | O avaliador abre o Argo CD sem login e vê as Applications                                       |
| `policy.default: role:anon`        | O anônimo só **vê** Applications, projetos e clusters. Não vê logs, não executa, não sincroniza |
| `exec.enabled: false`              | Sem terminal web dentro dos pods                                                                |
| `timeout.reconciliation: 60s`      | O Argo CD verifica o Git a cada 60 s; sem webhook, o GitHub não precisa alcançar o cluster      |
| health de `Application`            | Faz a root mostrar a saúde real das apps filhas                                                 |
| `dex` e `notifications` desligados | Não são usados; economiza memória                                                               |
| `resources`                        | Limites de CPU e memória enxutos para o cluster pequeno                                         |

### `charts/root/`

Um chart Helm mínimo com um único template, a Application `root`:

- aponta para `gitops/apps` no repositório, que será criado na Etapa 2;
- `automated: prune + selfHeal`: o que for apagado do Git sai do cluster, e o que for mudado à mão volta ao que está no Git;
- **`finalizer`**: quando a root é apagada (`make down`), o Argo CD apaga tudo o que criou. É isso que remove o Load Balancer antes do destroy.

### `outputs.tf`

A URL do Argo CD e o comando para ver a senha inicial do `admin`.

## O que acontece no primeiro `make up`

| Passo          | Tempo aproximado | O que esperar                                                         |
|----------------|------------------|-----------------------------------------------------------------------|
| `state-bucket` | segundos         | Cria `gs://<projeto>-tfstate`                                         |
| `bootstrap`    | 1 a 2 min        | O plano mostra 1 import, as APIs, o orçamento e a chave. Digite `yes` |
| `infra`        | 10 a 15 min      | A criação do cluster é a parte demorada                               |
| `creds`        | segundos         | O `kubectl` passa a apontar para o cluster                            |
| `platform`     | 2 a 4 min        | O Argo CD sobe                                                        |
| Fim            | —                | Aparece o IP do Load Balancer: aponte o DuckDNS para ele              |

**É esperado** que a Application `root` fique com erro até a Etapa 2 entrar na `main`: ela aponta para `gitops/apps`, que ainda não existe.

## O que o primeiro apply real mostrou

| Ponto                                  | Resultado                                                                                                                              |
|----------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------|
| Conexão pelo endpoint DNS, sem CA      | Funciona: Terraform e kubectl falam com o cluster só com o token do gcloud                                                             |
| Versão do GKE no canal REGULAR         | 1.36.6: o `remove_default_node_pool` pode ser removido numa limpeza futura                                                             |
| Cota de vCPU do trial                  | Suficiente para os 3 nós `e2-standard-2`                                                                                               |
| Erro 1: `Identity Pool does not exist` | As permissões do bucket rodaram antes do cluster existir. Correção: referenciar o `workload_pool` do cluster, o que cria a dependência |
| Erro 2: `no cached repo found` no Helm | O provider lia o Helm global da máquina, com cache apagado. Correção: repositórios e cache próprios em `terraform/platform/.helm/`     |

Os dois erros viraram commits `fix(...)` próprios. Num `make up` do zero eles não acontecem mais.

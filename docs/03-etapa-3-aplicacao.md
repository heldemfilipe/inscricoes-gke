# 03 - Etapa 3: a aplicação, arquivo por arquivo

Esta etapa põe o **Pretix** no ar em `https://inscricoes.meu-retiro.duckdns.org`, com:
- o banco PostgreSQL gerenciado pelo **CloudNativePG**, em primário e réplica;
- **backup contínuo** no bucket GCS da Etapa 1;
- o **Valkey** como cache e fila de tarefas.

Também reorganiza os namespaces **por tipo** ([0010](decisions/0010-namespaces-por-tipo.md)), o que move os componentes da Etapa 2 para `services`.

## Onde cada coisa fica

```mermaid
flowchart LR
  subgraph services
    tr[Traefik]
    cm[cert-manager]
    ss[Sealed Secrets]
  end
  subgraph applications
    px[Pretix<br/>web + worker + cron]
    pvc[(pretix-dados)]
  end
  subgraph databases
    op[Operador CNPG<br/>+ plugin Barman]
    pg[(pretix-db<br/>primário + réplica)]
    vk[(Valkey)]
  end
  tr -->|inscricoes.*| px
  px --- pvc
  px --> pg
  px --> vk
  op -. gerencia .-> pg
  pg -->|WAL + backup diário<br/>Workload Identity| gcs[(GCS pg-backups)]
```

| Namespace      | O que tem                                                  |
|----------------|------------------------------------------------------------|
| `services`     | Traefik, cert-manager e Sealed Secrets (vieram da Etapa 2) |
| `databases`    | Operador CNPG, plugin de backup, `pretix-db` e Valkey      |
| `applications` | Pretix                                                     |

**Ordem das ondas na `root`:**
- **Onda 0:** Traefik, cert-manager, Sealed Secrets e o operador CNPG.
- **Onda 1:** os emissores do Let's Encrypt e o plugin de backup, que usa o cert-manager para o próprio TLS.
- **Onda 2:** a rota do Argo CD e o Pretix.

## Arquivos

### `gitops/apps/templates/` (Applications novas)

| Arquivo                    | O que faz                                                                                  |
|----------------------------|--------------------------------------------------------------------------------------------|
| `cloudnative-pg.yaml`      | Operador do CNPG em `databases` (onda 0). Usa `ServerSideDiff`, porque os CRDs são grandes |
| `plugin-barman-cloud.yaml` | Plugin de backup, no mesmo namespace do operador, como ele exige (onda 1)                  |
| `pretix.yaml`              | A aplicação (onda 2). Passa ao chart o domínio e o nome do bucket, que vêm do Terraform    |

As Applications da Etapa 2 (`traefik.yaml`, `cert-manager.yaml`, `cert-manager-issuers.yaml`, `sealed-secrets.yaml`) só mudaram o destino para `services`.

### `gitops/aplicacao/pretix/` (chart próprio)

| Arquivo                     | O que faz                                                                                            |
|-----------------------------|------------------------------------------------------------------------------------------------------|
| `values.yaml`               | Imagem, tamanho dos discos, recursos e o número de processos da web, num lugar só                    |
| `templates/_helpers.tpl`    | Os endereços internos e a configuração do Pretix por variável de ambiente, usada pelos 2 contêineres |
| `templates/banco.yaml`      | Cluster `pretix-db`, destino do backup (`pretix-backup`) e backup diário (`pretix-db-diario`)        |
| `templates/valkey.yaml`     | Valkey e o seu Service                                                                               |
| `templates/pretix.yaml`     | Disco `pretix-dados`, Deployment e Service do Pretix                                                 |
| `templates/rota.yaml`       | Certificado e rota HTTPS de `inscricoes.<domínio>`                                                   |
| `templates/senha-db-*.yaml` | A senha do banco, selada, em 2 cópias. **Gerados pelo `make seal-db`** (veja abaixo)                 |

**`banco.yaml`:**
- **2 instâncias** com antiafinidade obrigatória: primário e réplica nunca ficam no mesmo nó. Se o nó do primário for retomado, o CNPG promove a réplica.
- **`bootstrap.initdb`** cria o banco `pretix` com o dono `pretix`, usando a senha do Secret `pretix-db-credenciais`.
- **`plugins` com `isWALArchiver`:** cada WAL (o registro de cada mudança no banco) vai para o bucket assim que fecha. Junto com o backup base diário, isso permite restaurar **qualquer momento dos últimos 14 dias**, e não só "o backup de ontem".
- **`ObjectStore`:**
  - aponta para `gs://<projeto>-pg-backups/`, com `gkeEnvironment: true`. Não há chave JSON: o pod usa a identidade da ServiceAccount `databases/pretix-db`, que o Terraform liberou no bucket;
  - retenção de 14 dias, igual à regra de ciclo de vida do bucket.
- **`ScheduledBackup`:**
  - todo dia às 03:00 de Brasília (06:00 UTC);
  - com `immediate: true`, faz um backup logo na criação. Se o Workload Identity estiver errado, isso aparece na subida, e não no dia em que for preciso restaurar.

**`valkey.yaml`:**
- Uma réplica, **sem disco** (`--save ""`, `--appendonly no`): é cache e fila.
- `maxmemory 200mb` com `volatile-lru`: quando enche, descarta só chaves com prazo de validade (o cache), nunca a fila de tarefas.
- Roda sem root, sem escalada de privilégio, com sistema de arquivos somente leitura e sem nenhuma *capability*. Passaria no Pod Security `restricted`.

**`pretix.yaml`:** decisão em [0011](decisions/0011-pretix-em-um-pod.md).
- **1 réplica, estratégia `Recreate`:** a web e o worker precisam ver a mesma `/data`, e o disco do GKE só monta em um nó por vez.
- **initContainer `migrate`:** roda as migrações do banco antes de tudo. Se o banco ainda não responde, ele falha e o Kubernetes tenta de novo, até as tabelas estarem prontas.
- **Contêiner `pretix`** em modo `all` (nginx, gunicorn e worker Celery):
  - não migra (`AUTOMIGRATE=skip`), porque o initContainer já fez isso;
  - o `readinessProbe` usa `/healthcheck/`, que consulta o banco e o cache;
  - os probes mandam o cabeçalho `Host` com o domínio público. O Pretix responde 400 a qualquer outro domínio, e o kubelet chama pelo IP do pod.
- **Contêiner `cron`:** roda `pretix cron` a cada 5 minutos (expira pedidos não pagos, libera vagas e anda a fila de espera). Sem root e sem escalada de privilégio.
- **`fsGroup: 15371`:** o disco novo vem com dono root, e isso deixa o usuário do Pretix gravar nele.

**Configuração do Pretix (`_helpers.tpl`):** o Pretix lê `PRETIX_<SEÇÃO>_<CHAVE>` como se fosse o `pretix.cfg`.

| Variável                               | Por quê                                                                                                                               |
|----------------------------------------|---------------------------------------------------------------------------------------------------------------------------------------|
| `PRETIX_PRETIX_URL`                    | Endereço público. Também define a origem aceita contra CSRF                                                                           |
| `..._TRUST_X_FORWARDED_FOR` / `_PROTO` | O TLS termina no Traefik, que envia o IP real e o `https`. Sem isso, o Pretix acharia que o acesso foi em HTTP                        |
| `PRETIX_LOCALE_*`                      | Português (de Portugal) e horário de Brasília. O pt-BR ainda é "em incubação" no Pretix, e a imagem oficial não traz os arquivos dele |
| `PRETIX_DATABASE_*`                    | Banco em `pretix-db-rw.databases`, o Service que sempre aponta para o primário. A senha vem do Secret                                 |
| `PRETIX_REDIS_*`, `PRETIX_CELERY_*`    | Valkey: cache no banco 0, fila no 1 e resultados no 2                                                                                 |

A chave secreta do Django não é configurada: o Pretix a gera no primeiro start e a guarda em `/data/.secret`, no disco.

### A senha do banco (`make seal-db`)

Secret não atravessa namespace. O CNPG lê a senha em `databases`, e o Pretix a lê em `applications`. Por isso o alvo:
1. gera uma senha aleatória (`openssl rand`), que fica só numa variável do shell e não é impressa;
2. sela a mesma senha **duas vezes**, uma para cada namespace;
3. grava `templates/senha-db-databases.yaml` e `templates/senha-db-applications.yaml`.

Os dois arquivos só abrem dentro do cluster e podem ir para o Git. O alvo se recusa a sobrescrever, porque trocar a senha de um banco já criado é outro procedimento.

### Mudanças fora do `gitops/`

| Arquivo                        | Mudança                                                                                                 |
|--------------------------------|---------------------------------------------------------------------------------------------------------|
| `terraform/infra/variables.tf` | `db_namespace` de `pretix` para `databases`: o IAM do bucket passa a valer para `databases/pretix-db`   |
| `terraform/platform/main.tf`   | Cria o namespace `services` e põe nele a chave do Sealed Secrets (antes, no `kube-system`)              |
| `Makefile`                     | Alvo `seal-db`                                                                                          |
| `.trivyignore.yaml`            | Exceções do contêiner web do Pretix, cada uma com o motivo ([0011](decisions/0011-pretix-em-um-pod.md)) |

## Como foi validado (antes de aplicar)

| Checagem                                                              | Resultado                                                                 |
|-----------------------------------------------------------------------|---------------------------------------------------------------------------|
| `helm lint` e `helm template` do `gitops/apps` e do chart do Pretix   | 7 Applications; 10 recursos do Pretix, cada um no namespace certo         |
| `Cluster`, `ObjectStore` e `ScheduledBackup` contra o schema dos CRDs | Válidos, sem nenhum campo desconhecido                                    |
| `kubectl apply --dry-run=server` das Applications no cluster real     | Todas aceitas                                                             |
| `terraform plan` do `infra` e do `platform`                           | Só o esperado: IAM do bucket trocado; namespace `services` e chave movida |
| Trivy (`make scan`)                                                   | Limpo, com as exceções documentadas                                       |

## Como aplicar (a ordem importa)

1. **`make seal-db`** e commit dos dois `senha-db-*.yaml` nesta branch. Sem eles, o banco fica esperando o Secret e o Pretix não sobe.
2. **`make infra`.** O plano mostra `2 to add, 2 to destroy`, que é o IAM do bucket indo para `databases`.
3. **`make platform`, antes do merge.** O plano mostra `2 to add, 1 to destroy`: o namespace `services` e a chave do Sealed Secrets. Se o merge vier antes, o controller sobe em `services` sem a chave e gera uma nova.
4. **Merge do PR na `main`.** O Argo CD:
   - move Traefik, cert-manager e Sealed Secrets para `services`. O Service do Traefik é recriado com o mesmo IP, e o site fica fora por 1 a 2 minutos;
   - instala o CNPG e o plugin;
   - sobe o banco e, por último, o Pretix.
5. **Acompanhe:**

```bash
kubectl -n argocd get applications -w
kubectl -n databases get cluster,backup        # pretix-db "Cluster in healthy state"; backup "completed"
kubectl -n applications get pods,certificate   # pretix 2/2 Running; certificate READY True
gcloud storage ls gs://inscricoes-gke-517919-pg-backups/pretix-db/   # base/ e wals/
```

6. **Se o certificado falhar com `Timeout during connect`:** é a mesma corrida da Etapa 2. O Load Balancer recriado ainda não aceitava conexões quando o Let's Encrypt testou. Rode:

```bash
kubectl -n applications delete certificate pretix   # o Argo CD recria na hora
```

7. **Troque a senha do admin agora.** Em `https://inscricoes.meu-retiro.duckdns.org/control/`:
   - entre com `admin@localhost` e a senha `admin`, que o Pretix cria na primeira subida;
   - troque e-mail e senha em *Configurações da conta*;
   - ative a autenticação em dois fatores.
8. **Limpe os namespaces antigos**, que o Argo CD esvaziou mas não apaga:

```bash
kubectl delete namespace traefik cert-manager
```

## O que o primeiro apply real mostrou

| Sintoma                                                                                                   | Causa                                                                                                                                                                               | Correção                                                                                           |
|-----------------------------------------------------------------------------------------------------------|-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|----------------------------------------------------------------------------------------------------|
| Certificado `pretix` com a ordem `invalid` e `Timeout during connect`                                     | O Traefik foi recriado em `services`, e o Let's Encrypt testou antes de o Load Balancer novo aceitar conexões. A checagem do cert-manager passa por dentro do cluster e não percebe | `kubectl -n applications delete certificate pretix`: o Argo CD recria, e a emissão sai em segundos |
| `relation ... does not exist` nos logs, pod em 1/2                                                        | O contêiner tentou migrar antes de o banco existir (`Connection refused`). O entrypoint da imagem ignora a falha e sobe a web sem tabelas                                           | initContainer `migrate`, que falha e tenta de novo até o banco responder                           |
| `Bad Request: /healthcheck/` a cada 10 s, pod nunca fica pronto                                           | O kubelet chama pelo IP do pod, e o Pretix só aceita o próprio domínio                                                                                                              | Cabeçalho `Host` nos probes                                                                        |
| "Erro interno do servidor" no painel; `Missing staticfiles manifest entry for 'jsi18n/pt-br/djangojs.js'` | A tradução pt-BR é "em incubação", e a imagem oficial não gera os arquivos estáticos dela                                                                                           | Idioma padrão `pt-pt`, que vem pronto na imagem                                                    |

O backup, ao contrário, funcionou de primeira. O `ScheduledBackup` com `immediate: true` gravou o primeiro backup no bucket alguns segundos depois de o banco subir, o que prova o Workload Identity.

## Configurar o primeiro retiro (no painel do Pretix)

1. **Organizador** → **Eventos** → **Criar evento**.
2. **Produtos:** "Adulto", "Criança" e "Alojamento", com preço.
3. **Cotas:** a lotação do alojamento. É ela que impede vender mais vaga do que existe.
4. **Pagamento** → **Transferência bancária:** chave PIX e nome do recebedor nas instruções ([0009](decisions/0009-escopo-simplificado.md)). O pedido fica *pendente* e a vaga, reservada. A equipe confere o extrato e marca como pago em **Pedidos**.
5. **Fila de espera:** ligada, para quando a cota acabar.

## Próximo passo: um evento de teste

Para demonstrar o fluxo de inscrição e pagamento por PIX, siga o [tutorial do evento de teste](tutorial-evento-de-teste.md).

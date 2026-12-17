# 02 - Etapa 2: plataforma no GitOps, arquivo por arquivo

A Etapa 1 deixou o Argo CD rodando com uma Application `root` apontando para `gitops/apps`. Esta etapa cria essa pasta: a partir daqui, **tudo o que roda no cluster vem do Git**, e o Terraform não instala mais nada.

## O que entra no cluster

| Componente     | Namespace  | Para que serve                                                                       |
|----------------|------------|--------------------------------------------------------------------------------------|
| Traefik        | `services` | Porta de entrada: recebe o tráfego do Load Balancer (IP fixo) e entrega para as apps |
| cert-manager   | `services` | Pede e renova certificados HTTPS no Let's Encrypt, sozinho                           |
| Sealed Secrets | `services` | Abre os segredos cifrados que ficam no Git                                           |

> Na Etapa 3, os três componentes foram movidos dos namespaces `traefik`, `cert-manager` e `kube-system` para `services`, por causa da regra de namespaces por tipo ([0010](decisions/0010-namespaces-por-tipo.md)). Este guia já mostra os nomes novos.

## Como o Argo CD monta tudo (app-of-apps)

```mermaid
flowchart TD
  root[root<br/>Terraform] --> apps[gitops/apps<br/>chart com as Applications]
  apps -->|onda 0| tr[traefik]
  apps -->|onda 0| cm[cert-manager]
  apps -->|onda 0| ss[sealed-secrets]
  apps -->|onda 1| iss[cert-manager-issuers]
  apps -->|onda 2| rota[Certificate + IngressRoute<br/>argocd]
```

**Ondas (`sync-wave`):** o Argo CD só passa para a onda seguinte quando tudo da anterior está saudável.
- **Onda 0:** os charts dos componentes, que instalam os CRDs (tipos novos de recurso, como `Certificate` e `IngressRoute`).
- **Onda 1:** os emissores do Let's Encrypt, que **usam** esses CRDs.
- **Onda 2:** a rota HTTPS do Argo CD, que precisa do Traefik e do emissor prontos.

## O que ficou de fora

O Kyverno estava no plano desta etapa e saiu na revisão de escopo ([0009](decisions/0009-escopo-simplificado.md)). As regras de segurança dos pods ficam com o **Pod Security Admission**, nativo do Kubernetes, na Etapa 5.

## Arquivos

### `gitops/apps/` (o chart das Applications)

| Arquivo                               | O que faz                                                                                                             |
|---------------------------------------|-----------------------------------------------------------------------------------------------------------------------|
| `Chart.yaml`                          | Identifica a pasta como um chart Helm. A `root` renderiza este chart                                                  |
| `values.yaml`                         | Os valores que o Terraform passa (repositório, domínio, IP, bucket) e **as versões de todos os charts, num lugar só** |
| `templates/_helpers.tpl`              | Trechos reaproveitados por todas as Applications: a política de sync e a fonte "values" (o próprio repo)              |
| `templates/traefik.yaml`              | Application do Traefik. É a única que recebe o IP fixo vindo do Terraform                                             |
| `templates/cert-manager.yaml`         | Application do cert-manager                                                                                           |
| `templates/cert-manager-issuers.yaml` | Application dos emissores (onda 1). Aponta para uma pasta com YAML puro, não para um chart                            |
| `templates/sealed-secrets.yaml`       | Application do Sealed Secrets, instalada em `services`, onde o Terraform já pôs a chave                               |
| `templates/argocd-rota.yaml`          | Certificado e rota HTTPS do próprio Argo CD (onda 2). Fica aqui, e não numa Application, porque precisa do domínio    |

**A política de sync comum (`_helpers.tpl`):**
- `automated` com `prune` e `selfHeal`: o que sai do Git sai do cluster, e o que alguém muda à mão volta ao que está no Git.
- `CreateNamespace`: o Argo CD cria o namespace de destino.
- `ServerSideApply`: necessário para CRDs grandes, que passam do limite do `kubectl apply` comum.
- `retry`: na primeira subida, uma app pode depender de CRDs que outra ainda está instalando. O Argo CD tenta de novo, até 10 vezes.

**Multi-source:** cada Application de chart tem duas fontes:
1. o chart oficial, no repositório Helm do fornecedor;
2. este repositório, com o nome `values`.

O `$values/gitops/plataforma/<app>/values.yaml` diz ao Argo CD para usar o chart oficial com **os nossos valores**, versionados aqui. O chart não é copiado para dentro do repositório.

### `gitops/plataforma/traefik/values.yaml`

| Configuração                                       | Por quê                                                                                                                                                                 |
|----------------------------------------------------|-------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| 2 réplicas, `topologySpreadConstraints`, PDB       | Uma réplica em cada nó: se um nó spot for retomado, a outra continua atendendo. O PDB só vale para interrupção voluntária (drain, upgrade): a retomada do spot o ignora |
| `service.spec.loadBalancerIP` (vem da Application) | O GKE cria o Network Load Balancer com o IP `igreja-ingress`, reservado na Etapa 1                                                                                      |
| `externalTrafficPolicy: Local`                     | Preserva o IP real de quem acessa (logs e limite de tentativas por IP)                                                                                                  |
| Redirecionamento `web` → `websecure`               | Todo acesso HTTP volta como redirecionamento permanente para HTTPS                                                                                                      |
| `allowACMEByPass: true`                            | Exceção ao redirecionamento: o desafio do Let's Encrypt precisa responder em HTTP                                                                                       |
| Middleware `cabecalhos-seguranca`                  | Em toda resposta HTTPS: HSTS (1 ano), `nosniff`, proteção contra iframe de outro site e política de referrer                                                            |
| Dashboard desligado                                | O painel do Traefik não fica exposto na internet                                                                                                                        |
| `log` e `accessLog` em JSON                        | O Loki (Etapa 4) lê os campos (status, duração, rota) sem precisar de regex                                                                                             |
| `global.checkNewVersion: false`                    | O Traefik não fica consultando a internet por versão nova                                                                                                               |

### `gitops/plataforma/cert-manager/values.yaml`

- `crds.enabled: true` e `crds.keep: true`: o chart instala os CRDs e **não os apaga** se a Application for removida. Apagar o CRD apagaria todos os certificados do cluster.
- `leaderElection` no próprio namespace: não precisa de permissão no `kube-system`.
- Recursos pequenos e métricas ligadas. A coleta pelo Prometheus entra na Etapa 4.

### `gitops/plataforma/cert-manager-issuers/`

Dois `ClusterIssuer`, que podem emitir certificados para qualquer namespace:

| Emissor               | Quando usar                                                                                                   |
|-----------------------|---------------------------------------------------------------------------------------------------------------|
| `letsencrypt-staging` | Testes. O navegador não confia no certificado, mas não há limite de emissões                                  |
| `letsencrypt-prod`    | O de verdade. Limite de 50 certificados por semana por domínio; o cert-manager renova 30 dias antes de vencer |

**Como funciona o desafio HTTP-01:**
1. O cert-manager cria um Ingress temporário (classe `traefik`).
2. Esse Ingress responde `http://<host>/.well-known/acme-challenge/<token>`.
3. O Let's Encrypt acessa esse endereço e confirma que o domínio aponta para nós.
4. O certificado é emitido, e o Ingress temporário some.

**Por isso o DuckDNS precisa apontar para o IP `35.232.211.2` antes da emissão.**

### `gitops/plataforma/sealed-secrets/values.yaml`

- `fullnameOverride: sealed-secrets-controller`: o nome que o `kubeseal` procura por padrão.
- `keyrenewperiod: "0"`: **desliga a troca automática da chave**. Por padrão, o controller cria uma chave nova a cada 30 dias. Os segredos cifrados depois disso usariam uma chave que só existe dentro do cluster, e o `make down` a perderia. A chave única vem do Terraform (Etapa 1, decisão 0005).

### `gitops/apps/templates/argocd-rota.yaml`

- **`Certificate argocd`:** pede ao `letsencrypt-prod` um certificado para `argocd.meu-retiro.duckdns.org` e o guarda no Secret `argocd-tls`.
- **`IngressRoute argocd`:** o Traefik passa a atender esse endereço em HTTPS e entrega para o `argocd-server` na porta 80. O Argo CD fala HTTP internamente, e o TLS termina no Traefik.
- **`SkipDryRunOnMissingResource`:** na primeira subida, os CRDs `Certificate` e `IngressRoute` ainda não existem quando o Argo CD faz a checagem prévia. Essa opção pula a checagem só para esses recursos.

### Mudanças fora do `gitops/`

| Arquivo                                              | Mudança                                                                                                                                                                    |
|------------------------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `terraform/platform/charts/root/templates/root.yaml` | `retry` na `root`: sem isso, um sync automático que falha só seria tentado no próximo commit                                                                               |
| `Makefile` (`down`)                                  | Roda `creds` antes, para os `kubectl delete` valerem para este cluster e não para o contexto que estiver ativo; e uma falha agora para o `destroy` em vez de ser escondida |
| `Makefile` (`scan`)                                  | O Trivy ignora as pastas `.helm` e `.terraform`, que têm charts e providers de terceiros baixados                                                                          |

## Como foi validado (antes de aplicar)

| Checagem                                                          | Resultado                                                                                                                           |
|-------------------------------------------------------------------|-------------------------------------------------------------------------------------------------------------------------------------|
| `helm lint` e `helm template` do `gitops/apps`                    | 4 Applications, 1 Certificate e 1 IngressRoute gerados                                                                              |
| `helm template` de cada chart com os nossos valores               | O schema do Traefik apontou 2 chaves renomeadas na versão 43 (`globalArguments` → `global`, `logs` → `log`/`accessLog`), corrigidas |
| `kubectl apply --dry-run=server` das Applications no cluster real | Todas aceitas pela API                                                                                                              |
| Trivy (`make scan`)                                               | Limpo                                                                                                                               |

## Como aplicar

1. **DuckDNS apontando para `35.232.211.2`**. Teste com `nslookup argocd.meu-retiro.duckdns.org`.
2. **Merge do PR na `main`.** A `root` lê a `main`, e em até 60 s o Argo CD encontra o `gitops/apps` e começa as ondas.
3. **`make platform`** para aplicar o `retry` na `root`. O plano mostra `1 to change` (`helm_release.root`).
4. **Acompanhe** com `kubectl -n argocd get applications -w` ou no k9s (`:applications`). Deve levar de 3 a 6 minutos até tudo ficar `Synced` e `Healthy`.
5. **Confira:**

```bash
kubectl -n services get svc traefik          # EXTERNAL-IP = 35.232.211.2
kubectl get clusterissuer                   # letsencrypt-staging e letsencrypt-prod com READY True
kubectl -n argocd get certificate argocd    # READY True (pode levar 1 a 2 minutos)
curl -I http://argocd.meu-retiro.duckdns.org   # 308 para https
```

Depois, abra **https://argocd.meu-retiro.duckdns.org**: cadeado válido, e sem login você vê as Applications em modo somente leitura.

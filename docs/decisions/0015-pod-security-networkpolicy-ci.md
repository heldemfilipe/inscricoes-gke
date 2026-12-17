# 0015 - Pod Security, NetworkPolicy e CI de validação

## Contexto

Até a Etapa 4, a segurança estava na borda e nos segredos:
- só o Traefik exposto, com TLS;
- segredos selados;
- nós privados;
- Workload Identity, sem chave JSON.

Dentro do cluster, porém, qualquer pod falava com qualquer pod, e nada impedia um pod de pedir privilégio de root no nó.

E o que chega à `main` era validado só na máquina de quem fez o commit (pre-commit), não no GitHub.

O Kyverno ficou de fora ([0009](0009-escopo-simplificado.md)). O que faz falta aqui o próprio Kubernetes resolve.

## Decisão

**Pod Security Admission** (nativo), por namespace:

| Namespace             | Nível        | Por quê                                                                                                                                                 |
|-----------------------|--------------|---------------------------------------------------------------------------------------------------------------------------------------------------------|
| `services`            | `restricted` | Traefik, cert-manager, Sealed Secrets e Mailpit já passam                                                                                               |
| `databases`           | `restricted` | CNPG, plugin de backup e Valkey já passam                                                                                                               |
| `observability`       | `restricted` | Tudo passa, menos o node-exporter, que foi para um namespace próprio                                                                                    |
| `argocd`              | `restricted` | Já passa                                                                                                                                                |
| `applications`        | `baseline`   | A imagem oficial do Pretix usa `sudo` e roda o nginx como root ([0011](0011-pretix-em-um-pod.md)); `audit` e `warn` em `restricted` mostram o que falta |
| `observability-nodes` | `privileged` | Só o node-exporter, que lê rede, processos e pastas do nó                                                                                               |

Antes, cada nível foi testado com `kubectl label --dry-run=server`. Esse comando lista os pods que violariam o nível, sem aplicar nada.

**NetworkPolicy**, aplicada pelo Dataplane V2 (eBPF):
- **Entrada negada por padrão** em `applications`, `databases`, `services` e `observability`.
- Cada política libera uma origem:
  - o mesmo namespace;
  - o Prometheus (coleta de métricas);
  - o control plane, que chega aos webhooks e ao proxy da API pelos agentes `konnectivity` do `kube-system`;
  - o Traefik, que entrega o tráfego ao Pretix, ao Grafana e ao desafio HTTP-01 do certificado;
  - o Pretix, que acessa banco, Valkey e Mailpit;
  - a internet, que chega ao Traefik só nas portas HTTP e HTTPS.
- **Saída restrita só no Pretix:** DNS, banco, Valkey e Mailpit. Sem internet.
- O `argocd` usa as NetworkPolicies do próprio chart do Argo CD.

**CI de validação** (`.github/workflows/validacao.yaml`), em cada PR e push na `main`, só leitura e sem credencial:
- **Terraform:** `make validate` e `make lint`, os mesmos alvos usados na máquina local.
- **Segurança:** `make scan` (Trivy) e gitleaks em todo o histórico.
- **Kubernetes:** `helm lint` e render dos charts próprios e dos de terceiros com os nossos valores, e `kubeconform -strict` contra os schemas do Kubernetes e dos CRDs.
- **Alertas:** `promtool check rules`, `amtool check-config`, as rotas e o render da mensagem do Telegram.

## Alternativas descartadas

| Alternativa                                  | Por que não                                                                                                                                                         |
|----------------------------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| Kyverno ou Gatekeeper                        | Mais um componente para manter; os níveis do Pod Security cobrem o que importa aqui ([0009](0009-escopo-simplificado.md))                                           |
| Saída negada em todos os namespaces          | Cada componente precisaria da lista exata de destinos (API, metadata server do GKE, GCS, Let's Encrypt, Telegram, grafana.com); fácil quebrar backup ou certificado |
| `observability` inteiro em `privileged`      | Prometheus, Grafana e Loki ficariam sem restrição por causa de um DaemonSet                                                                                         |
| `trivy-action` e `gitleaks-action`           | A `trivy-action` teve as tags adulteradas num ataque à cadeia de suprimentos em 2025; binário do release com checksum é mais simples de auditar                     |
| CI que aplica (`terraform apply`, `kubectl`) | Exigiria credencial do GCP no GitHub; quem aplica no cluster é o Argo CD, de dentro, e o Terraform roda na máquina local                                            |

## Consequências

- **Um pod novo que peça privilégio é recusado** na hora da criação, com a regra violada na mensagem. Os pods que já existem não são afetados.
- **Um Pretix invadido fica preso:** não baixa ferramenta, não envia dados para fora e só alcança DNS, banco, Valkey e Mailpit.
- **Componente novo precisa da sua regra de entrada.** Sem ela, ele sobe, mas ninguém de fora do namespace o alcança. O sintoma é timeout, e não "connection refused".
- **`kubectl port-forward` continua funcionando:** ele entra pelo kubelet, sem passar pela rede dos pods.
- **O CI não substitui o dry-run no cluster.** Ele valida a forma (schema, PromQL, template), não o que só o servidor sabe, como webhooks e Pod Security.

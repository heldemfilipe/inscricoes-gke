# 0010 - Namespaces por tipo

## Contexto

Na Etapa 2, cada componente tinha o seu namespace (`traefik`, `cert-manager`) e o Sealed Secrets ficava no `kube-system`. Com o banco, o cache e a aplicação chegando, isso viraria um namespace por ferramenta, e um painel ou um alerta teria de listar cada um deles.

## Decisão

Um namespace por **tipo** de componente:

| Namespace       | O que entra                                                                |
|-----------------|----------------------------------------------------------------------------|
| `services`      | Serviços de plataforma: Traefik, cert-manager, Sealed Secrets              |
| `databases`     | Operador CloudNativePG, plugin de backup, o cluster `pretix-db` e o Valkey |
| `applications`  | A aplicação: Pretix                                                        |
| `observability` | Prometheus, Grafana, Loki, Alloy e Alertmanager (Etapa 4)                  |

Um tipo novo ganha um namespace novo. Ficam de fora os namespaces do próprio Kubernetes e do GKE (`kube-system`, `gke-managed-*`), e o `argocd`, que é criado pelo Terraform antes de tudo.

## Consequências

- **Filtro simples na observabilidade:** `{namespace="databases"}` no Loki ou no Prometheus pega todos os bancos; um alerta de "aplicação fora do ar" olha só `applications`.
- **Regras por namespace valem por tipo:** a NetworkPolicy e o Pod Security da Etapa 5 são escritos uma vez por tipo. Exemplo: `databases` só aceita conexão vinda de `applications`.
- **Secret não atravessa namespace.** O Pretix (`applications`) não consegue ler a senha que fica com o banco (`databases`). A mesma senha é selada em duas cópias, uma por namespace (`make seal-db`), sem um componente extra para espelhar Secrets.
- **O Sealed Secrets saiu do `kube-system`.** O Terraform agora cria o namespace `services` e põe a chave nele antes do controller subir. O `kubeseal` não é afetado, porque cifra offline com o certificado (`make seal-cert`).
- **IAM do backup acompanha:** o Workload Identity do bucket passou de `pretix/pretix-db` para `databases/pretix-db` (`terraform/infra`, variável `db_namespace`).
- **Ponto de atenção:** com vários componentes num namespace, uma NetworkPolicy "nega tudo" mal escrita derruba o tipo inteiro. As regras liberam por label do pod, não só por namespace.

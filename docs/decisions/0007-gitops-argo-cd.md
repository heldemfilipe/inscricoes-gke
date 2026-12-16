# 0007 - Argo CD (pull) no lugar de helmfile/pipeline (push)

## Contexto

No trabalho os deploys de cluster saem do pipeline (`helmfile sync` pelo GitLab agent, ou `helm_release` no Terraform). O pipeline **empurra** a mudança e precisa de credencial do cluster.

## Decisão

Argo CD, no padrão **app-of-apps**:

- O Terraform instala o Argo CD e uma Application `root` que aponta para `gitops/apps`.
- Cada componente (Traefik, cert-manager, kube-prometheus-stack, Pretix...) é uma Application filha. A ordem vem de `sync-wave`: CRDs e operadores primeiro, depois quem depende deles.
- `automated: prune + selfHeal`: o que for mudado à mão no cluster volta ao que está no Git.
- O repositório é público e o Argo CD o lê sem credencial. Polling de 60 s, sem webhook, então nada do GitHub precisa alcançar o cluster.
- Visitante anônimo só vê as Applications (`role:anon`): sem logs, sem exec, sem sync.

## Comparação

|                       | Push (pipeline)                | Pull (Argo CD)                     |
|-----------------------|--------------------------------|------------------------------------|
| Credencial do cluster | Fica no CI                     | Não sai do cluster                 |
| Drift                 | Só corrigido no próximo deploy | Corrigido em segundos              |
| Rollback              | Rodar o pipeline de novo       | `git revert`                       |
| Visibilidade          | Logs do job                    | Árvore de recursos e saúde ao vivo |

## Consequências

- O CI do GitHub só valida (fmt, validate, tflint, Trivy, kubeconform) e não guarda nenhum segredo.
- O `terraform apply` roda localmente com as credenciais do `gcloud`.

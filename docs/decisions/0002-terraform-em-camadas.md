# 0002 - Terraform em três camadas, state no GCS

## Decisão

| Camada      | O que cria                                                                                  | Sobrevive ao `make down`? |
|-------------|---------------------------------------------------------------------------------------------|---------------------------|
| `bootstrap` | APIs, bucket do state (adotado com `import`), alerta de orçamento, chave do Sealed Secrets  | sim                       |
| `infra`     | VPC, subnet, Cloud NAT, IP do LB, GKE, node pool, service account dos nós, bucket de backup | não                       |
| `platform`  | Chave do Sealed Secrets no cluster, Argo CD, Application raiz                               | não                       |

- **State remoto no GCS**: versionado, com acesso uniforme e sem acesso público. Cada camada tem seu `prefix`. As camadas leem as anteriores com `terraform_remote_state`.
- **Bucket criado pelo gcloud e adotado com `import`**: resolve o problema do ovo e da galinha sem passar o state de local para remoto à mão.
- **Terraform só até o Argo CD**: tudo o que roda dentro do cluster vem do Git. O Terraform não conhece Traefik, Prometheus nem o Pretix.

## Alternativas

| Opção                                                         | Por que não                                                                       |
|---------------------------------------------------------------|-----------------------------------------------------------------------------------|
| Uma camada só                                                 | Um erro no Helm travaria o plan da rede; destruir o cluster levaria o state junto |
| Tudo por `helm_release` (como no template de EKS do trabalho) | O Terraform vira gerenciador de apps e não corrige drift entre um apply e outro   |
| State local                                                   | Some se o notebook quebrar; não tem lock nem versionamento                        |

## Consequências

- A ordem importa: `bootstrap` → `infra` → `platform` para subir, e o contrário para destruir (`make up` e `make down` cuidam disso).
- O `make down` apaga a Application raiz antes do destroy, para o Argo CD remover o Service LoadBalancer e os PVCs. Senão a forwarding rule e os discos ficariam órfãos e cobrando.

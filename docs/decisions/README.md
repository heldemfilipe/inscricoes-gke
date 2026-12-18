# Decisões de arquitetura

Cada decisão tem um arquivo próprio: o contexto, o que foi escolhido, as alternativas descartadas e o custo da escolha.

| #                                             | Decisão                                                                         | Status |
|-----------------------------------------------|---------------------------------------------------------------------------------|--------|
| [0001](0001-gke-standard-zonal-spot.md)       | GKE Standard zonal com nós spot                                                 | aceita |
| [0002](0002-terraform-em-camadas.md)          | Terraform em três camadas, state no GCS                                         | aceita |
| [0003](0003-rede-privada-nat-lb.md)           | Nós privados, Cloud NAT e Network Load Balancer com IP fixo                     | aceita |
| [0004](0004-acesso-ao-control-plane.md)       | Control plane pelo endpoint DNS com IAM                                         | aceita |
| [0005](0005-chave-do-sealed-secrets.md)       | Chave do Sealed Secrets gerada pelo Terraform                                   | aceita |
| [0006](0006-workload-identity-backup.md)      | Workload Identity direto na ServiceAccount para o backup                        | aceita |
| [0007](0007-gitops-argo-cd.md)                | Argo CD (pull) no lugar de helmfile/pipeline (push)                             | aceita |
| [0008](0008-stack-open-source.md)             | Stack de observabilidade e o que ficou de fora                                  | aceita |
| [0009](0009-escopo-simplificado.md)           | Escopo simplificado e PIX pelo meio de pagamento nativo                         | aceita |
| [0010](0010-namespaces-por-tipo.md)           | Namespaces por tipo (services, databases, applications, observability)          | aceita |
| [0011](0011-pretix-em-um-pod.md)              | Pretix em um pod, com a imagem oficial                                          | aceita |
| [0012](0012-observabilidade-enxuta.md)        | Observabilidade enxuta: métricas pelo Traefik, logs pela API e Watchdog externo | aceita |
| [0013](0013-email-de-teste-mailpit.md)        | E-mail do Pretix para um servidor de teste (Mailpit)                            | aceita |
| [0014](0014-desligamento-noturno.md)          | Desligamento noturno dos nós (22h00 às 06h30)                                   | aceita |
| [0015](0015-pod-security-networkpolicy-ci.md) | Pod Security, NetworkPolicy e CI de validação                                   | aceita |
| [0016](0016-testes-de-carga-e-falha.md)       | Teste de carga e experimentos de falha no cluster de verdade                    | aceita |
| [0017](0017-arquitetura-para-producao.md)     | Arquitetura para produção, por porte                                            | proposta |

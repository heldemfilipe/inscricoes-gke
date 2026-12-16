# 0001 - GKE Standard zonal com nós spot

## Contexto

O projeto roda com o crédito do trial do GCP e precisa ficar no ar alguns dias por pouco dinheiro. O free tier do GKE cobre só a **taxa de gestão** de um cluster zonal ou Autopilot. Os nós são cobrados normalmente.

## Decisão

- **Standard**, não Autopilot. O Autopilot cobra por pod (requests) e impõe mínimos por container; com uma stack de observabilidade cheia de DaemonSets e pods pequenos, o custo ficaria menos previsível. No Standard eu escolho o tipo de nó, uso spot e controlo os DaemonSets.
- **Zonal** (`us-central1-a`). Um cluster regional replica o control plane em 3 zonas, mas não entra no free tier.
- **Spot** `e2-standard-2`, autoscaling de 3 a 4 nós. O spot custa de 60% a 90% menos e pode ser retomado pelo Google com 30 s de aviso.
- **Upgrade com surge 0 e unavailable 1**: nenhum nó extra durante upgrades, para não passar do limite de vCPUs do trial.
- **Canal REGULAR**: o GKE atualiza control plane e nós sozinho, na janela das 03:00 (Brasília).

## Alternativas

| Opção                           | Por que não                                                                |
|---------------------------------|----------------------------------------------------------------------------|
| Autopilot                       | Custo por pod e menos controle sobre os nós                                |
| Regional                        | Paga a taxa de gestão                                                      |
| Nós on-demand                   | Cerca de 3 vezes o custo dos spot                                          |
| Karpenter (o que eu uso no EKS) | No GKE o cluster autoscaler já é nativo; o Karpenter para GCP não é maduro |

## Consequências

- A perda de um nó spot precisa ser tolerada: réplicas espalhadas, PDB e banco com réplica (CloudNativePG). Isso vira experimento documentado, e não risco escondido.
- Zonal: se a zona cair, o cluster cai junto. Aceito para o laboratório. Em produção: regional e um pool on-demand para o banco.

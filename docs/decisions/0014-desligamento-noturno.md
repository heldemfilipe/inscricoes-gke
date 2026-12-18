# 0014 - Desligamento noturno dos nós (22h00 às 06h30)

## Contexto

Os 3 nós spot custam o mesmo às 3h da manhã e às 15h, mas de madrugada ninguém se inscreve num retiro nem abre o Grafana. Em geral, o projeto só precisa estar no ar durante o dia, para a demonstração.

O `make down` resolve pausas longas, mas destrói cluster e rede: subir de novo leva uns 15 minutos e passa de novo pela emissão dos certificados.

## Decisão

- **Cloud Scheduler**, no fuso `America/Sao_Paulo`, dispara um **Cloud Workflow** às 22h00 (`desligar-nos-22h`) e às 06h30 (`ligar-nos-06h30`), todos os dias.
- **Desligar:** o Workflow `liga-desliga-nos` desliga o autoscaling do pool, espera 2 minutos, zera o pool e confere no grupo de instâncias se ele chegou mesmo a 0. Se sobrar nó, zera de novo, até 3 vezes; se ainda sobrar, a execução termina como FAILED. **Ligar:** volta para 3 nós e religa o autoscaling (3 a 4, `ANY`), igual ao `gke.tf`. O conector espera cada operação terminar, porque o GKE só aceita uma operação por vez no cluster.
- **Service account `agendador-nos`** com o papel próprio `agendadorNos`: só `container.clusters.get`, `container.clusters.update`, `container.operations.get` e `compute.instanceGroupManagers.get` (para contar os nós), mais `roles/workflows.invoker` para o Scheduler iniciar o Workflow. Ela não enxerga nada dentro do Kubernetes.
- **Fora do horário:** `make nos-desligar` e `make nos-ligar` executam o mesmo Workflow.
- **Dead man's switch:** o check do healthchecks.io passa para o modo Cron (`* 7-21 * * *`, fuso de Brasília). À noite ele não espera pings, e não dispara "cluster caiu" toda noite.

## Alternativas descartadas

| Alternativa                                 | Por que não                                                                                                 |
|---------------------------------------------|-------------------------------------------------------------------------------------------------------------|
| Só `setSize 0` no Scheduler, sem Workflow   | O autoscaler, com mínimo de 3, religaria os nós; e o Scheduler não espera uma operação para começar a outra |
| CronJob dentro do cluster                   | Desliga, mas não consegue religar: com 0 nós, não há onde ele rodar                                         |
| `make down` toda noite e `make up` de manhã | 15 minutos para subir, certificados reemitidos, e alguém precisa lembrar de rodar                           |
| Mínimo 0 no autoscaling                     | O autoscaler só remove nós ociosos; com Pretix, banco e observabilidade rodando, nunca chegaria a 0         |

## Consequências

- **Economia:** cerca de 35% do custo dos nós (8h30 de 24h). Load Balancer, IP fixo e discos continuam cobrando, e a taxa do cluster já é coberta pelo free tier zonal.
- **Fora do ar à noite:** Pretix, Argo CD, Grafana e alertas. Para inscrições reais, o horário teria de ser revisto, ou o desligamento suspenso na época de inscrições (`gcloud scheduler jobs pause desligar-nos-22h`).
- **Na volta, às 06h30:** os discos remontam e o CNPG reergue primário e réplica. Pode chegar algum alerta passageiro enquanto os pods sobem.
- **Um `make infra` feito à noite religa os nós**, porque o Terraform devolve o autoscaling ao declarado.
- **Custo do Workflow e do Scheduler:** dentro da cota gratuita (3 jobs do Scheduler por conta de faturamento, 5.000 passos do Workflows por mês).

## O que aconteceu em 17/12/2026

O desligamento das 22h00 terminou como SUCCEEDED, mas deixou 2 nós ligados. Os logs do GCP mostraram a sequência:

1. O GKE concluiu "desligar o autoscaling" em 8 s.
2. O Workflow mandou zerar o pool, e os pods dos nós drenados ficaram sem lugar.
3. O cluster-autoscaler, ainda ativo por alguns segundos, criou 2 nós novos para eles. As VMs foram criadas com o user-agent `cluster-autoscaler`.

Duas correções:
- **A espera de 2 minutos** antes de zerar o pool.
- **A conferência no fim.** O Workflow só diz que deu certo quando o grupo de instâncias está em 0.

O último nó pode levar **até 1 hora** para sair. A réplica do Traefik que sobra não tem para onde ir, e o PodDisruptionBudget exige uma disponível. O GKE respeita o PDB por até 1 hora antes de remover o nó. Por isso o conector espera até 75 minutos.

O PDB continua como está: ele protege o Traefik nos upgrades de dia, que é para o que existe.

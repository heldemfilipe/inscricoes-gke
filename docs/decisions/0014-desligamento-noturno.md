# 0014 - Desligamento noturno dos nós (22h00 às 06h30)

## Contexto

Os 3 nós spot custam o mesmo às 3h da manhã e às 15h, mas de madrugada ninguém se inscreve num retiro nem abre o Grafana. Em geral, o projeto só precisa estar no ar durante o dia, para a demonstração.

O `make down` resolve pausas longas, mas destrói cluster e rede: subir de novo leva uns 15 minutos e passa de novo pela emissão dos certificados.

## Decisão

- **Cloud Scheduler**, no fuso `America/Sao_Paulo`, dispara um **Cloud Workflow** às 22h00 (`desligar-nos-22h`) e às 06h30 (`ligar-nos-06h30`), todos os dias.
- **Desligar:** o Workflow `liga-desliga-nos` desliga o autoscaling do pool e o zera. **Ligar:** volta para 3 nós e religa o autoscaling (3 a 4, `ANY`), igual ao `gke.tf`. O conector espera cada operação terminar, porque o GKE só aceita uma operação por vez no cluster.
- **Service account `agendador-nos`** com o papel próprio `agendadorNos`: só `container.clusters.get`, `container.clusters.update` e `container.operations.get`, mais `roles/workflows.invoker` para o Scheduler iniciar o Workflow. Ela não enxerga nada dentro do Kubernetes.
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

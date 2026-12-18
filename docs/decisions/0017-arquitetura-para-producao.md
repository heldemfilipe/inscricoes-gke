# 0017 - Arquitetura para produção, por porte

**Status: proposta, não implementada.** O que está no repositório é a versão de laboratório. Este documento diz o que mudaria com usuários reais, e em que porte.

## Contexto

Várias decisões deste projeto foram tomadas por custo e prazo: cluster zonal, nós spot, Pretix em um pod, banco dentro do cluster e painéis na internet. Elas servem para um retiro pequeno em laboratório, mas não são o desenho de produção.

Os limites que orientam o desenho:

| Limite                                  | Valor                                              | Origem                                           |
|-----------------------------------------|----------------------------------------------------|--------------------------------------------------|
| Pretix atual, 1 pod                     | ~10 requisições/s, 30 a 40 usuários ao mesmo tempo | Medido ([0016](0016-testes-de-carga-e-falha.md)) |
| Perda do nó do Pretix                   | ~4 min fora do ar                                  | Medido ([0016](0016-testes-de-carga-e-falha.md)) |
| Pedidos por evento com vagas limitadas  | ~500 por minuto, mesmo com mais hardware           | [Documentação do Pretix][escala]                 |
| Pedidos por evento com vagas ilimitadas | ~1.500 por minuto                                  | [Documentação do Pretix][escala]                 |

Com vagas limitadas, o Pretix trava o evento para não vender a mesma vaga duas vezes. Mais pods aumentam quantas pessoas navegam, mas não quantas reservas um evento processa. Acima disso, a solução é **fila de espera**. Eventos de igrejas diferentes não disputam a mesma trava; o limite passa a ser o banco que compartilham.

## Decisão

**Desenhar primeiro para produção e depois reduzir por custo, registrando cada corte.** O desenho depende do porte:

| Tema         | Igreja pequena                                 | Igreja grande                          | Todas as igrejas do Brasil                       |
|--------------|------------------------------------------------|----------------------------------------|--------------------------------------------------|
| Onde roda    | Serviço pronto ou 1 VM                         | GKE regional                           | GKE regional, em várias células                  |
| Banco        | Na VM com backup externo, ou Cloud SQL pequeno | Cloud SQL Enterprise com HA            | Cloud SQL Enterprise Plus ou AlloyDB, por célula |
| Cache e fila | Na VM                                          | Memorystore com HA                     | Memorystore com HA, por célula                   |
| Arquivos     | Disco da VM                                    | Filestore (NFS)                        | Cloud Storage, com imagem própria                |
| Borda        | HTTPS                                          | Load balancer, Cloud CDN e Cloud Armor | O mesmo, mais fila de espera na entrada          |
| Painéis      | Só por túnel                                   | IAP ou VPN, com SSO                    | IAP, com SSO e acesso por equipe                 |
| Operação     | Um voluntário                                  | 1 ou 2 pessoas de infraestrutura       | Time de plataforma com plantão                   |

### Igreja pequena: sem Kubernetes

O custo maior não é a máquina, é ter alguém para atualizar, fazer backup e atender quando cair. Sem ninguém técnico, um serviço pronto é a primeira opção. Com um voluntário técnico, uma VM com Docker Compose. Mesmo nesse porte: HTTPS, backup fora da VM, restauração testada e MFA no admin.

### Igreja grande: GKE regional

- **Imagem própria, sem root**, com web, worker e cron separados. Isso destrava várias réplicas e o nível `restricted` ([0011](0011-pretix-em-um-pod.md)).
- **HPA na web**, com 3 ou mais réplicas espalhadas em 3 zonas e PDB.
- **Filas separadas no worker**: um servidor de e-mail lento não para as inscrições.
- **Migração do banco num Job** antes do deploy, e não em cada réplica.
- **Abertura das inscrições**: réplicas aumentadas antes do horário, porque o HPA é lento para um pico instantâneo; CDN para CSS, JS e imagens; fila de espera na entrada; abertura dividida por grupo, quando possível.
- **Spot só para o worker em segundo plano.** Web e banco em nós comuns.
- **Autopilot** avaliado primeiro, se o time for pequeno: o SLA do control plane é igual ao do regional.

### Brasil inteiro: células

Várias cópias iguais e independentes, cada uma com web, worker, banco e cache, atendendo um grupo de igrejas. No Pretix, cada igreja é um organizador.

- Uma falha atinge parte das igrejas, não todas.
- O crescimento é previsível: encheu, cria outra célula.
- A atualização começa por uma célula e depois segue para as outras.

As células ficariam em São Paulo (`southamerica-east1`), com cópia do banco e do backup em outra região. Cada uma sai do mesmo módulo Terraform e de um ApplicationSet do Argo CD. O roteamento de cada igreja para a sua célula precisaria ser construído.

### Banco fora do cluster

Em produção, **Cloud SQL com alta disponibilidade**. No laboratório, o CloudNativePG mostrou failover e restauração com baixo custo, mas patch, failover e backup ficam com o time, e o banco cai junto com o cluster.

- **HA ligado é obrigatório**: instância em uma zona só não tem [SLA][sla-sql].
- A instância reserva não serve leitura. Para isso, cria-se uma réplica e usa-se a seção `[replica]` do Pretix. Um proxy que separa leitura e escrita sozinho pode vender vaga que já acabou.
- Com muitos pods, é preciso um pool de conexões. O [gerenciado][pool] exige a edição Enterprise Plus; na Enterprise, PgBouncer.
- Memorystore **sem modo cluster**: a configuração do Pretix documenta Sentinel, mas não Redis Cluster.

O banco dentro do cluster continua válido com exigência de várias nuvens ou on-premises e um time que opere PostgreSQL: 3 instâncias em 3 zonas, em nós dedicados que não sejam spot.

### Painéis fora da internet

No laboratório, Grafana (com login) e Argo CD (leitura anônima) ficam públicos para facilitar a avaliação. Em produção, nada administrativo fica exposto:

| Situação                  | Acesso                                        |
|---------------------------|-----------------------------------------------|
| Dia a dia                 | IAP com SSO e MFA, ou rede interna com VPN    |
| Emergência                | `kubectl port-forward`, com acesso registrado |
| Prometheus e Alertmanager | Nunca públicos (já é assim)                   |

O port-forward não é o acesso padrão porque exige credencial do cluster até de quem só quer ver gráficos, e cai junto com o terminal. O [IAP][iap] confere a identidade antes de a requisição chegar ao painel. Ele funciona no load balancer do Google, então esses painéis deixariam de entrar direto pelo Traefik.

### Resiliência

As metas vêm antes da arquitetura: RTO (quanto tempo fora), RPO (quanto dado perder) e SLO.

| Falha                 | Laboratório                | Produção                                               |
|-----------------------|----------------------------|--------------------------------------------------------|
| Pod ou nó             | Site fora até o pod voltar | Outras réplicas atendem                                |
| Zona                  | Tudo fora                  | Cluster regional e Cloud SQL com HA                    |
| Região                | Tudo fora                  | Cópia em outra região e roteiro de virada testado      |
| Dado apagado por erro | Restauração do backup      | O mesmo, com backup em outro projeto e contra exclusão |
| Deploy ruim           | Voltar pelo Git            | Canary com volta automática                            |

O [SLA do control plane][sla-gke] é de 99,5% no cluster zonal e 99,95% no regional.

### Observabilidade

- Métricas e logs guardados **fora do cluster**, com meses de histórico. Hoje são 7 dias, dentro dele.
- Alertas por SLO, sobre o que o usuário sente: erro, latência e inscrições concluídas por minuto. Cada alerta com um roteiro.
- Ferramenta de plantão com escalonamento; Telegram só para avisos.
- Traces com OpenTelemetry e teste sintético externo do fluxo de inscrição, além do Watchdog.

### Segurança e gestão

- Cloud Armor com WAF e limite por IP, com folga para quem usa o mesmo Wi-Fi na igreja.
- Secret Manager com rotação. Imagens em registry privado, assinadas e verificadas na entrada do cluster.
- Projetos GCP separados para homologação e produção, com aprovação antes de publicar.
- **LGPD**: inscrição em evento religioso pode revelar convicção religiosa, que é dado sensível, e retiros envolvem menores. Pede apoio jurídico, prazo de retenção e registro de acesso.
- PIX com confirmação automática por um provedor. Conferir a licença do Pretix antes de oferecê-lo como serviço a outras igrejas.

## Alternativas descartadas

| Alternativa                               | Por que não                                                                                              |
|-------------------------------------------|----------------------------------------------------------------------------------------------------------|
| O mesmo desenho para todos os portes      | Kubernetes pesa demais para uma igreja pequena, e um cluster único é risco demais para o país inteiro    |
| Só aumentar pods ou nós                   | O disco só monta em um nó, e a trava por evento continua                                                 |
| Um ambiente gigante para todas as igrejas | Uma falha ou atualização ruim derruba todas ao mesmo tempo                                               |
| Pretix no Cloud Run                       | Tem fila, cron e disco compartilhado; exigiria redesenho. Seria a primeira opção para uma API sem estado |
| Duas regiões ativas, com escrita nas duas | Banco bem mais complexo. Só se o RTO exigir                                                              |

## Consequências

Cortes feitos neste laboratório, com o risco aceito:

| Produção               | Aqui                                                   | Risco aceito                        | Rever quando            |
|------------------------|--------------------------------------------------------|-------------------------------------|-------------------------|
| Cluster regional       | Zonal ([0001](0001-gke-standard-zonal-spot.md))        | A zona cai, o site cai              | Houver SLO definido     |
| Nós comuns             | Só spot ([0001](0001-gke-standard-zonal-spot.md))      | Retomada com 30 s de aviso          | Houver usuário real     |
| Várias réplicas da web | 1 pod ([0011](0011-pretix-em-um-pod.md))               | ~4 min fora se o nó cair            | O pico passar do medido |
| Cloud SQL com HA       | CloudNativePG                                          | Operação do banco por conta própria | Houver dado real        |
| Painéis com IAP e SSO  | Públicos                                               | Tentativas de invasão               | Antes de ir a produção  |
| Ligado 24 horas        | Desliga à noite ([0014](0014-desligamento-noturno.md)) | Site fora das 22h00 às 06h30        | Houver usuário real     |

- O custo sobe bastante, e não foi calculado aqui. Os preços precisam ser levantados para a região e o porte escolhidos.
- Nada disto foi testado. Cada porte pede o próprio teste de carga, porque o banco pode virar o gargalo antes da web.

[escala]: https://docs.pretix.eu/self-hosting/scaling/
[sla-gke]: https://cloud.google.com/kubernetes-engine/sla
[sla-sql]: https://cloud.google.com/sql/sla
[pool]: https://docs.cloud.google.com/sql/docs/postgres/managed-connection-pooling
[iap]: https://docs.cloud.google.com/iap/docs/enabling-kubernetes-howto

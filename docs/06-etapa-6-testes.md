# 06 - Etapa 6: teste de carga e experimentos de falha

As etapas anteriores montaram o sistema e diziam como ele **deveria** se comportar. Esta etapa mede como ele **se comporta**:
- **quantas pessoas o site aguenta** na abertura das inscrições, quando o link cai no grupo da igreja e todo mundo entra ao mesmo tempo;
- **o que o usuário sente** quando o banco, um nó ou o próprio Pretix caem;
- **se os alertas avisam**, e em quanto tempo;
- **se o backup volta.**

Tudo foi rodado em 17/12/2026 no cluster de verdade, com o site público, e não numa cópia. Os números abaixo são os medidos.

A decisão e as consequências estão no [ADR 0016](decisions/0016-testes-de-carga-e-falha.md).

## Arquivos

| Arquivo                                         | O que faz                                                                                                                                                        |
|-------------------------------------------------|------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `testes/evento-de-teste.py`                     | Cria o evento `/igreja-teste/retiro-2027/` pelo shell do Pretix, sem senha: 2 produtos, 300 vagas, PIX fictício, loja no ar em modo de teste. Pode rodar de novo |
| `testes/carga/abertura-inscricoes.js`           | O teste de carga (k6): abre a página do evento, põe 1 inscrição no carrinho e esvazia o carrinho                                                                 |
| `testes/restauracao/pretix-db-restauracao.yaml` | Um banco novo, `pretix-db-restauracao`, criado a partir do backup no GCS. Temporário, fora do GitOps                                                             |
| `terraform/infra/backup.tf`                     | Permissão **só de leitura** no bucket para o banco restaurado                                                                                                    |
| `Makefile`                                      | `make evento-teste` e `make carga`                                                                                                                               |

**Por que o teste coloca no carrinho, e não só abre a página:**
- Pôr no carrinho reserva a vaga na quota.
- Isso escreve no banco e passa pela fila de tarefas do Pretix (Celery, no Valkey). É o caminho mais pesado.
- Só abrir a página testaria o cache.

O carrinho é esvaziado em seguida, a vaga volta, e nenhum pedido é criado.

## 1. Carga: a abertura das inscrições

```bash
make evento-teste   # uma vez
make carga          # 8 minutos: sobe até 30 usuários, depois até 100, segura 4 min e desce
```

| Medida (100 usuários simultâneos) | Resultado         | Limite (o mesmo dos alertas) |
|-----------------------------------|-------------------|------------------------------|
| Requisições que falharam          | **46%**           | 5%                           |
| Carrinhos reservados              | **10%**           | 95%                          |
| p95 da página do evento           | **11 s**          | 2 s                          |
| Vazão máxima                      | ~10 requisições/s |                              |
| CPU do Pretix / do banco primário | ~1 CPU / 1,2 CPU  |                              |

**O site não aguentou 100 pessoas ao mesmo tempo.** O limite fica em cerca de 10 requisições/s, uns 30 a 40 usuários navegando juntos.

Por quê:
- O Pretix roda 3 processos web (gunicorn). Cada um atende uma requisição por vez.
- Acima disso, as requisições fazem fila até o usuário desistir.
- O banco primário trabalhou mais que o próprio Pretix, porque cada página calcula as vagas disponíveis.

Para um retiro de igreja, com algumas centenas de inscritos ao longo de dias, o limite basta. Para a abertura com o link no grupo, ele fica no limite.

**O que faria para escalar, em ordem:**
1. **Fila de espera do Pretix.** O Pretix já tem um recurso nativo que limita quantas pessoas compram ao mesmo tempo e põe o resto numa fila com aviso. É a solução de quem vende ingresso de show.
2. **Mais processos web:** de 3 para 5, com mais memória (2 GiB para 3 GiB).
3. **Nó maior** (`e2-standard-4`) para o Pretix e o banco.

Separar o Pretix em vários pods exigiria um disco compartilhado ([0011](decisions/0011-pretix-em-um-pod.md)).

## 2. Experimentos de falha

Os três experimentos rodaram com 10 usuários, uma carga que o site aguenta sem erro. Assim, todo erro medido é efeito da falha. O k6 grava cada requisição, e a janela de queda foi contada segundo a segundo.

| Experimento                                               | Site fora                         | Carrinhos OK | Recuperação                                                                                                                   |
|-----------------------------------------------------------|-----------------------------------|--------------|-------------------------------------------------------------------------------------------------------------------------------|
| **Matar o primário do banco** (`kubectl delete pod`)      | ~10 s (8 requisições), 10 s lento | 98%          | O CNPG promoveu a réplica; 2 de 2 instâncias em 30 s                                                                          |
| **Perder o nó do primário e do Prometheus** (apagar a VM) | ~30 s, e 70 s lento               | 95%          | Failover do banco; Prometheus de volta em menos de 97 s; VM recriada pelo grupo de instâncias em 129 s; réplica nova em 146 s |
| **Perder o nó do Pretix** (apagar a VM)                   | **253 s**                         | 19%          | Pod recriado em outro nó; ~70 s baixando a imagem do Pretix (813 MB) no nó novo                                               |

**O que eles mostram:**
- **O banco é a parte mais resistente.** A réplica em outro nó, uma decisão da Etapa 3, transforma uma queda de nó em 30 s de erro.
  - A lentidão depois vem da réplica nova sendo reconstruída: ela copia o banco inteiro.
- **O Pretix é o ponto fraco, e já se sabia.** Com 1 pod e um disco que só funciona num nó de cada vez, perder o nó dele derruba o site por uns 4 minutos ([0011](decisions/0011-pretix-em-um-pod.md)). Num nó spot, o Google pode retomar a máquina a qualquer momento.
  - Para reduzir: deixar a imagem já baixada em todos os nós, com um DaemonSet que só faz o pull. Isso tiraria ~70 s.
  - Separar o Pretix em mais pods exigiria um disco compartilhado.
- **Spot custa menos, e o preço é este:** 4 minutos fora quando o nó do Pretix é retomado.

## 3. Os alertas, testados de verdade

A carga e as falhas foram a primeira vez em que os alertas viram problema real. Três não funcionaram como deviam:

| Alerta           | O que aconteceu                                                                                                                                                                                                                                         | Correção                                                                                |
|------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|-----------------------------------------------------------------------------------------|
| `PretixErros5xx` | Não viu nada em nenhum teste. Na carga, as falhas chegam como **499** (o usuário desistiu de esperar), e não como 5xx. Com o Pretix sem pod, o Traefik responde **503 no router**, antes de chegar ao serviço, e a regra olhava só a métrica do serviço | Passa a olhar o router, conta 5xx e 499, e espera 2 min em vez de 5. Severidade crítica |
| `PretixLento`    | Disparou na carga de base, mas só depois de 10 minutos, quando o pico já tinha passado                                                                                                                                                                  | Espera 3 min em vez de 10                                                               |
| Histograma       | Os baldes do Traefik paravam em 5 s, e o p95 travou em 5,00 s enquanto o usuário esperava 11 s                                                                                                                                                          | Baldes até 30 s                                                                         |

**`PretixForaDoAr` funcionou:** disparou 3 min 25 s depois de o nó do Pretix ser apagado, e a resolução chegou no Telegram. Ele demora porque o Kubernetes leva ~1 min para declarar o nó perdido, e a regra espera mais 2 min.

**A mensagem apontava para o lugar errado.** O 📍 mostrava `applications › kube-prometheus-stack-kube-state-metrics-...`, que é o pod que *coleta* a métrica, e não o Pretix.
- O mesmo erro aconteceria no alerta de disco, que apontaria para o kubelet, e no de certificado, que apontaria para o cert-manager.
- As regras agora guardam só os labels que importam (`max by (namespace, deployment)`).
- O template procura primeiro deployment, statefulset e disco, e só depois o pod.

**Watchdog:** o Prometheus ficou fora menos de 2 minutos ao perder o nó, abaixo dos 5 minutos de tolerância do healthchecks.io. Por isso, corretamente, não houve aviso.

## 4. Reservas de CPU

O banco **reservava 100m e usou 1,2 CPU** no pico. A reserva (*request*) é o que o agendador do Kubernetes usa para decidir onde cada pod cabe. Com 100m, ele achava que o banco era leve e podia colocar outros pods pesados no mesmo nó.

| Pod    | Antes | Depois | Pico medido |
|--------|-------|--------|-------------|
| Banco  | 100m  | 500m   | 1,2 CPU     |
| Pretix | 250m  | 500m   | ~1 CPU      |

**Por que o Pretix reserva metade do pico:**
- A primeira tentativa foi reservar 1 CPU. Com ela, o Pretix não coube em nenhum dos 3 nós, e o autoscaler ligou um 4º.
- No meio disso, o site ficou ~3 min fora: o Deployment usa `Recreate`, então derruba o pod antigo antes de o novo ter onde rodar.
- Com 500m, ele volta a caber nos 3 nós. Como não há limite de CPU, no pico ele usa a CPU livre do nó mesmo assim.

Esse incidente foi o primeiro alerta real do projeto no Telegram, e foi ele que mostrou o 📍 errado.

**Efeito colateral nos alertas padrão:** com as reservas novas, o `KubeCPUOvercommit` do kube-prometheus-stack passou a disparar:

|                                                                               | CPU  |
|-------------------------------------------------------------------------------|------|
| Reservado por todos os pods (quase metade é do `kube-system`, do próprio GKE) | 4,54 |
| Sobra se o maior nó cair (5,79 − 1,93)                                        | 3,86 |
| Excesso                                                                       | 0,68 |

O alerta parte do princípio de que há sempre um nó de folga ligado. Aqui, a folga vem de ligar outra máquina:
- o autoscaler sobe até 4 nós;
- o grupo de instâncias recria a VM perdida (129 s, medido acima).

Por isso ele foi desligado (`defaultRules.disabled`), com o motivo no values. O de memória (`KubeMemoryOvercommit`) continua ligado.

## 5. Restauração do backup

O backup só vale se volta. O teste cria um banco **novo** a partir do bucket e não mexe no de verdade:

```bash
# 1. Permissão de leitura no bucket para o banco restaurado (uma vez)
make infra

# 2. Banco novo a partir do backup base do dia mais todos os WALs até agora
kubectl apply -f testes/restauracao/pretix-db-restauracao.yaml
kubectl -n databases get cluster pretix-db-restauracao -w   # até "Cluster in healthy state"

# 3. Compare com o original
kubectl -n databases exec pretix-db-restauracao-1 -c postgres -- psql -U postgres -d pretix -c "select count(*) from pretixbase_event"

# 4. Apague (o CNPG apaga o disco junto)
kubectl -n databases delete cluster pretix-db-restauracao
```

| Medida                                              | Resultado                                                               |
|-----------------------------------------------------|-------------------------------------------------------------------------|
| Tempo até o banco restaurado ficar pronto           | **114 s**                                                               |
| Organizadores, eventos, produtos, pedidos, usuários | Iguais aos do original: 2, 1, 2, 1, 1                                   |
| Último registro do log de ações                     | Igual ao do original, até o milésimo de segundo                         |
| O evento `retiro-2027`                              | **Está no restaurado**, mas foi criado 7 h depois do último backup base |

A última linha é a prova do backup contínuo:
- O backup base do dia é das 12h48 UTC.
- O evento foi criado às 19h30 UTC.
- Ele só existe no banco restaurado porque os WALs, enviados ao bucket a cada mudança, foram aplicados por cima do backup base.

**O que pode ser perdido:** o que ainda não foi para o bucket, ou seja, o WAL aberto no momento da queda. São no máximo alguns minutos.

**Só leitura de propósito:** o banco restaurado tem uma ServiceAccount própria, com permissão só de leitura no bucket. Um erro no teste não tem como apagar nem sobrescrever o backup do banco de verdade.

## Não executado

| Experimento                                                  | Por quê                                                          |
|--------------------------------------------------------------|------------------------------------------------------------------|
| Drift e self-heal do Argo CD                                 | Fora do escopo escolhido para esta etapa                         |
| `make down` seguido de `make up` com os mesmos SealedSecrets | Leva uns 30 minutos e recria tudo; fica para depois              |
| Métrica por router contando o 503 de quando não há pod       | Configurada e coletada, mas só aparece numa nova queda do Pretix |

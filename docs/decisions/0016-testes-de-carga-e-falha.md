# 0016 - Teste de carga e experimentos de falha no cluster de verdade

## Contexto

Até a Etapa 5, o comportamento sob carga e sob falha era só esperado: réplica do banco em outro nó, alertas com limites escolhidos de cabeça, backup contínuo que nunca tinha sido restaurado.

A dor do projeto é a abertura das inscrições, quando o link chega ao grupo da igreja e todo mundo entra ao mesmo tempo. Só uma medição responde se o site aguenta.

## Decisão

- **k6** contra o site público: página do evento e carrinho, que é o caminho que escreve no banco e na fila de tarefas.
  - Um perfil de pico: até 100 usuários.
  - Um perfil constante e leve, para os experimentos.
- **Evento de teste criado por script** (`testes/evento-de-teste.py`), no shell do Pretix, sem senha e repetível.
- **Falhas reais, com o site sob carga:**
  - matar o pod primário do banco;
  - apagar a VM do nó do primário e do Prometheus;
  - apagar a VM do nó do Pretix.
- **Restauração num banco novo** (`pretix-db-restauracao`), com permissão só de leitura no bucket, comparada com o original e apagada depois.
- **Os resultados mudam o sistema:** os alertas que falharam foram corrigidos, e as reservas de CPU passaram a seguir o medido.

## Alternativas descartadas

| Alternativa                                       | Por que não                                                                                                                                              |
|---------------------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------------|
| Só abrir a página no teste de carga               | Testaria o cache; o gargalo real é a reserva de vaga, que escreve no banco                                                                               |
| Fluxo completo até o pedido                       | Cria pedidos de verdade e prende o script ao HTML do checkout; o carrinho já exercita a quota                                                            |
| Chaos Mesh ou Litmus                              | Mais um operador para instalar; `kubectl delete pod` e `gcloud compute instances delete` reproduzem as falhas que importam aqui: pod e nó spot           |
| Restaurar por cima do banco de verdade            | Um erro apagaria os dados; o banco novo prova o mesmo sem risco                                                                                          |
| Escalar o Pretix para aguentar 100 usuários agora | Exige disco compartilhado ou nó maior ([0011](0011-pretix-em-um-pod.md)); o limite medido basta para o retiro, e o caminho para escalar ficou registrado |

## Consequências

- **Limite conhecido:** cerca de 10 requisições/s, uns 30 a 40 usuários ao mesmo tempo. Acima disso, a fila de espera nativa do Pretix é o primeiro passo.
- **Custo da decisão de 1 pod medido:** perder o nó do Pretix deixa o site ~4 minutos fora.
- **Alertas corrigidos pelo que aconteceu, e não pelo que se imaginava:**
  - erro olhando o router, com 503 e 499;
  - lentidão em 3 min;
  - histograma até 30 s;
  - local certo na mensagem.
- **Reservas de CPU pelo medido:** banco e Pretix com 500m. A reserva de 1 CPU para o Pretix foi testada e revertida, porque mantinha um 4º nó ligado.
- **`KubeCPUOvercommit` desligado.** Com as reservas novas (4,54 CPU reservadas, contra 3,86 nos 2 nós que sobram se o maior cair), esse alerta padrão do kube-prometheus-stack ficaria disparado o tempo todo. Ele parte do princípio de que há sempre um nó de folga ligado. Aqui, a folga vem de ligar outra máquina: o autoscaler sobe até 4 nós, e o grupo de instâncias recria a VM perdida, como medido (VM de volta em 129 s). O equivalente para memória (`KubeMemoryOvercommit`) continua ligado.
- **Backup provado:** o restaurado tinha até o evento criado 7 h depois do último backup base.
- **Cada experimento é repetível**, com os comandos em [docs/06-etapa-6-testes.md](../06-etapa-6-testes.md).

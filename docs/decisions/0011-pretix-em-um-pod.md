# 0011 - Pretix em um pod, com a imagem oficial

## Contexto

O Pretix tem três processos: a web (nginx + gunicorn), o worker de tarefas (Celery, que gera PDFs de ingresso e fatura) e o cron (`runperiodic`, que expira pedidos não pagos e anda a fila de espera). A web serve os arquivos que o worker gera, então **os dois precisam ver a mesma pasta `/data`**.

No GKE, um disco comum (Persistent Disk, `ReadWriteOnce`) só monta em um nó por vez.

## Decisão

- **Uma réplica**, com a imagem oficial `pretix/standalone` em modo `all` (web + worker no mesmo contêiner) e um contêiner `cron` ao lado, no mesmo pod. Os dois usam o disco `pretix-dados`.
- Estratégia `Recreate`: o pod novo só sobe depois que o antigo solta o disco.
- As migrações do banco rodam num initContainer (`migrate`), antes da web. Se o banco ainda não estiver pronto, o pod reinicia em vez de subir a web sem tabelas. Com uma réplica, não há duas migrações ao mesmo tempo.
- **Pod Security `baseline`** no namespace `applications` (Etapa 5), e não `restricted`: o entrypoint oficial usa `sudo` para subir o supervisord, e o nginx roda como root na porta 80.

## Alternativas descartadas

| Alternativa                                               | Por que não                                                                                                         |
|-----------------------------------------------------------|---------------------------------------------------------------------------------------------------------------------|
| Web com 2+ réplicas e Filestore (NFS, `ReadWriteMany`)    | O Filestore mais barato custa uns US$ 200 por mês, mais que o cluster inteiro                                       |
| Arquivos num bucket (django-storages)                     | Não vem na imagem oficial: exigiria imagem própria e configuração que o Pretix não documenta para Docker            |
| Imagem própria sem root (gunicorn + nginx sem privilégio) | Permitiria `restricted` e várias réplicas sem nginx interno, mas é mais uma imagem para construir e manter no prazo |

## Consequências

- **Sem alta disponibilidade na web:** se o nó spot do Pretix for retomado, o site fica fora de 1 a 2 minutos, enquanto o disco remonta em outro nó. O banco não tem esse problema: primário e réplica ficam em nós diferentes e o CNPG faz o failover.
- **Escala vertical:** para o pico da abertura das inscrições, aumenta-se CPU e o número de processos do gunicorn (`pretix.workers`), não o número de pods. O teste de carga da Etapa 6 mede até onde isso vai.
- **Exceções do Trivy registradas** (`.trivyignore.yaml`) para o contêiner web: escalada de privilégio, root, sistema de arquivos gravável e porta 80. O contêiner `cron` roda sem root e sem escalada.
- **Senha padrão do admin:** a primeira migração cria `admin@localhost` com a senha `admin`. Trocar a senha logo após o deploy é passo obrigatório do guia.
- **Idioma:** o painel e a loja ficam em português de Portugal. A imagem oficial não traz os arquivos da tradução pt-BR, que o Pretix ainda marca como "em incubação".
- **Próximo passo:** uma imagem própria sem root, que destrava `restricted`, várias réplicas da web, a tradução pt-BR e o fim das exceções.

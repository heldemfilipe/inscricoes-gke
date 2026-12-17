# 0009 - Escopo simplificado e PIX pelo meio de pagamento nativo

## Contexto

O plano inicial tinha uns 15 componentes. O desafio pede quatro coisas: a aplicação, o GKE, a observabilidade e a segurança. Cada componente a mais é uma peça para manter, explicar e depurar, num prazo de 2 dias. Revisando o plano, também apareceu uma lacuna: a dor principal é conferir PIX à mão, e nenhuma etapa dizia como o Pretix recebe PIX.

## Decisão

| Saiu                  | Ficou no lugar                                                      | Motivo                                                                                                                                |
|-----------------------|---------------------------------------------------------------------|---------------------------------------------------------------------------------------------------------------------------------------|
| Kyverno e 3 políticas | Pod Security Admission (`restricted`), nativo do Kubernetes         | Um label no namespace barra pod root e privilegiado. Sem controlador extra interceptando toda criação de pod                          |
| Tempo + OpenTelemetry | Métricas e logs                                                     | O Pretix (Django) precisaria de instrumentação na imagem. Métricas do Traefik já dão latência e erro por rota                         |
| Uptime Kuma           | Alerta do Prometheus e `Watchdog` para um dead man's switch externo | O Uptime Kuma roda no mesmo cluster: se ele cai, o monitor cai junto. O `Watchdog` avisa justamente quando os alertas param de chegar |
| E-mail nos alertas    | Só Telegram                                                         | Sem servidor SMTP nem senha de e-mail para guardar                                                                                    |

**PIX:** o meio de pagamento nativo **"Transferência bancária"** do Pretix, com a chave PIX nas instruções. A inscrição fica *pendente* e já reserva a vaga na cota; a equipe confere o extrato e marca como paga no painel.

## Alternativas descartadas

| Alternativa                                          | Por que não agora                                                                                             |
|------------------------------------------------------|---------------------------------------------------------------------------------------------------------------|
| Plugin de PIX automático (ex.: `pretix-pix-openpix`) | Exige imagem própria do Pretix e conta num provedor de pagamento. Fica como próximo passo                     |
| Manter tudo e cortar a Etapa 6                       | O teste de carga é o que mostra a solução aguentando a abertura das inscrições, que é a dor de pico do README |

## Consequências

- Menos 4 componentes. As etapas 2, 4 e 5 ficam menores.
- A conferência do PIX continua manual, mas **num lugar só e com status por inscrição**. Isso já resolve o overbooking e o "quem pagou?", que eram as dores maiores.
- Não há trace por requisição. Para achar uma rota lenta, usam-se as métricas por rota do Traefik e os logs.
- Regras como "proibir a tag `latest`" não são checadas no cluster. Se fizerem falta, entram no CI (`kubeconform` e checagem de manifests).

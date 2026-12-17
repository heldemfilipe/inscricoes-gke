# 0013 - E-mail do Pretix para um servidor de teste (Mailpit)

## Contexto

O Pretix manda e-mail em vários momentos: confirmação da inscrição com as instruções do PIX, aviso de pagamento confirmado, lembrete de prazo, vaga liberada na fila de espera.

Sem servidor de e-mail configurado, ele tenta `localhost:25` e cada envio vira `Error sending email` no log. O pedido é criado mesmo assim, mas a demonstração fica sem uma parte do fluxo.

Um SMTP de verdade exige conta num provedor e, para não cair em spam, um domínio com SPF e DKIM, que o DuckDNS não oferece.

## Decisão

- **Mailpit** (open source, licença MIT) no namespace `services`. Ele recebe tudo o que o Pretix envia e mostra numa tela web, **sem entregar a ninguém**.
- O Pretix aponta para `mailpit.services.svc.cluster.local:1025`, com remetente `inscricoes@<domínio>`.
- **Tela só por `kubectl port-forward`:** os e-mails têm nome e e-mail dos inscritos.
- Os e-mails ficam num `emptyDir`: são os 500 últimos e somem quando o pod reinicia.
- Contêiner sem root, com sistema de arquivos somente leitura e sem acesso à API do Kubernetes.

## Alternativas descartadas

| Alternativa                        | Por que não                                                                                      |
|------------------------------------|--------------------------------------------------------------------------------------------------|
| Gmail SMTP com senha de app        | E-mail real, mas sai da conta pessoal, com limite de 500 por dia, e exige mais um segredo selado |
| Provedor transacional (Brevo etc.) | Conta externa e domínio com SPF/DKIM para não cair em spam; o DuckDNS não permite registros TXT  |
| Deixar sem e-mail                  | Erro no log a cada pedido, e o fluxo de confirmação fica invisível na demonstração               |

## Consequências

- **Ninguém recebe e-mail de verdade.** Para usar com inscritos reais, trocam-se `email.host` e `email.port` nos valores do Pretix e soma-se usuário e senha num Secret selado. O resto não muda.
- A Etapa 5 precisa liberar na NetworkPolicy o tráfego de `applications` para `services`, na porta 1025.

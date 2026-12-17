# Tutorial: um evento de teste com pagamento por PIX

Roteiro para montar, em uns 15 minutos, um retiro de demonstração e fazer uma inscrição de ponta a ponta:

```text
inscrição → pedido pendente → PIX → confirmação → vaga ocupada
```

**Use só dados fictícios.** A "conta bancária" é um texto que o Pretix mostra para quem se inscreve; nada é cobrado. O pagamento é confirmado à mão por quem organiza, como na igreja ([0009](decisions/0009-escopo-simplificado.md)).

> Os rótulos estão como aparecem no painel em português de Portugal ([0011](decisions/0011-pretix-em-um-pod.md)), com o nome em inglês entre parênteses quando a tradução pode variar.


> **Atalho:** `make evento-teste` cria este mesmo evento por script (com 300 vagas, para o teste de carga), sem passar pelo painel ([testes/evento-de-teste.py](../testes/evento-de-teste.py)).

## 0. Antes de começar

- Entre em `https://inscricoes.meu-retiro.duckdns.org/control/` com `admin@localhost`.
- Se a senha ainda for `admin`, troque agora: menu do usuário (canto superior direito) → **Definições da conta** (*Account settings*).
- Ligue o **Modo de administrador** (*Admin mode*) na barra do topo. Sem ele, não aparece a opção de criar organizador.

## 1. Organizador

O organizador é quem promove os eventos (a igreja). Cada evento pertence a um.

1. **Organizadores** (*Organizers*) → **Criar um novo organizador**.
2. Preencha:

| Campo                          | Valor de teste                     |
|--------------------------------|------------------------------------|
| Nome                           | Igreja de Teste                    |
| Forma abreviada (*Short form*) | `igreja-teste` (vira parte da URL) |

3. Salve. O Pretix cria uma equipe de administradores com o seu usuário.

## 2. Evento

1. Dentro do organizador: **Eventos** → **Criar um novo evento**.
2. Primeira tela: organizador `Igreja de Teste`, idioma **Português (Portugal)**, e **evento único** (não é série).
3. Segunda tela:

| Campo                         | Valor de teste                                          |
|-------------------------------|---------------------------------------------------------|
| Nome                          | Retiro de Jovens 2027 (teste)                           |
| Forma abreviada               | `retiro-2027` (a URL fica `/igreja-teste/retiro-2027/`) |
| Data de início e de fim       | Uma sexta e o domingo seguinte, daqui a alguns meses    |
| Local                         | Sítio de Teste, Cidade Fictícia                         |
| Moeda                         | BRL (já vem como padrão)                                |
| Fuso horário                  | America/Sao_Paulo (já vem como padrão)                  |
| Taxa de imposto (*Sales tax*) | Deixe vazio                                             |

4. Na terceira tela (copiar configurações de outro evento), não copie nada.

## 3. Produtos e vagas

No Pretix, **produto** é o que se compra e **quota** é quantas vagas existem. É a quota que impede o overbooking.

1. **Produtos** → **Criar um novo produto**:

| Campo | Valor de teste                                    |
|-------|---------------------------------------------------|
| Nome  | Inscrição - Jovem                                 |
| Preço | 350,00                                            |
| Quota | Crie uma nova: **Vagas do retiro**, tamanho **5** |

2. Crie um segundo produto, **Inscrição - Criança (até 10 anos)**, a 150,00, na **mesma quota**. Jovens e crianças disputam as mesmas 5 vagas, como os quartos do sítio.
3. Opcional: em **Produtos** → **Perguntas** (*Questions*), adicione "Telefone (WhatsApp)" e "Restrição alimentar", obrigatórias.

## 4. Pagamento por PIX

1. **Definições** (*Settings*) → **Plugins**: confirme que **Transferência bancária** (*Bank transfer*) está ativo.
2. **Definições** → **Pagamento** → **Transferência bancária** → **Definições**:

| Campo                                    | Valor de teste                  |
|------------------------------------------|---------------------------------|
| Ativar meio de pagamento                 | marcado                         |
| Tipo de conta (*Bank account type*)      | **Outro** (*Other*), e não SEPA |
| Dados bancários (*Bank account details*) | O texto abaixo                  |
| Prazo de pagamento (*Payment term*)      | 3 dias                          |

   Texto dos dados bancários:

```text
PIX - chave aleatória (FICTÍCIA, só para demonstração):
00000000-0000-0000-0000-000000000000
Favorecido: Igreja de Teste
Envie o comprovante pelo WhatsApp da secretaria com o código do pedido.
```

3. Salve.

Com o prazo de 3 dias, um pedido não pago **expira sozinho** (é o contêiner `cron` que faz isso) e a vaga volta para a quota.

## 5. Abrir a loja em modo de teste

1. No painel do evento, o aviso **A loja está offline** leva à página de estado da loja (*Shop status*).
2. Ligue o **Modo de teste** (*Test mode*): os pedidos ficam marcados como teste e podem ser apagados depois.
3. Clique em **Pôr em linha** (*Go live*). O Pretix recusa se faltar produto, quota ou meio de pagamento, e diz o que falta.

## 6. Inscrever-se como participante

1. Numa janela anônima, abra `https://inscricoes.meu-retiro.duckdns.org/igreja-teste/retiro-2027/`.
2. Escolha 1 Jovem, preencha nome, e-mail (pode ser fictício) e as perguntas, e escolha **Transferência bancária**.
3. A página do pedido mostra o código (por exemplo `ABC12`), o status **pendente** e o texto do PIX.

> **E-mail:** os e-mails não chegam a ninguém: vão para o **Mailpit**, um servidor de e-mail de teste no cluster ([0013](decisions/0013-email-de-teste-mailpit.md)). Para ver a confirmação com as instruções do PIX, como o participante veria: ```bash kubectl -n services port-forward svc/mailpit 8025 ``` e abra `http://localhost:8025`.

## 7. Confirmar o pagamento (lado da secretaria)

1. No painel: **Pedidos** → abra o pedido `ABC12`.
2. **Marcar como pago** (*Mark as paid*) e confirme.
3. O status vira **pago**. A página do participante já mostra o ingresso.

## 8. Mostrar o fim do overbooking

1. Faça mais 4 inscrições até as 5 vagas da quota acabarem.
2. Tente a 6ª: o produto aparece como **esgotado**.
3. Opcional: em **Definições** → **Fila de espera**, ative a fila. A 6ª pessoa entra nela e o Pretix oferece a vaga sozinho quando um pedido pendente expirar ou for cancelado.

| Dor da igreja (Google Forms + PIX) | O que a demonstração mostrou                      |
|------------------------------------|---------------------------------------------------|
| Mais inscritos que vagas           | A quota fecha nas 5 vagas                         |
| Ninguém sabe quem pagou            | Lista de pedidos com status pendente ou pago      |
| Vaga presa por quem nunca pagou    | O prazo de 3 dias expira o pedido e libera a vaga |

## 9. Limpar

- Com o modo de teste ligado: na página de estado da loja, **Apagar todos os pedidos de teste**.
- Ou apague o evento inteiro: **Definições** → **Apagar evento**.

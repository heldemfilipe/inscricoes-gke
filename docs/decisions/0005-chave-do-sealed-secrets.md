# 0005 - Chave do Sealed Secrets gerada pelo Terraform

## Contexto

O Sealed Secrets cifra segredos com a chave pública do controller. Só a chave privada, dentro do cluster, decifra. O SealedSecret pode ir para um repositório público.

Por padrão o controller gera a própria chave na primeira subida. Este laboratório é destruído e recriado (`make down` / `make up`), e com isso a chave mudaria e **todos os SealedSecrets do Git deixariam de abrir**.

## Decisão

- A camada `bootstrap`, que não é destruída, gera o par de chaves (`tls_private_key` + certificado autoassinado).
- A camada `platform` cria o Secret `sealed-secrets-bootstrap-key` no namespace `services` (no `kube-system` até a Etapa 3, veja a [0010](0010-namespaces-por-tipo.md)) com a label `sealedsecrets.bitnami.com/sealed-secrets-key=active` **antes** do controller subir. O controller adota essa chave.
- O `make seal-cert` exporta o certificado público, e o `kubeseal --cert` cifra **sem acesso ao cluster**.

## Alternativas

| Opção                                                    | Por que não                                                                |
|----------------------------------------------------------|----------------------------------------------------------------------------|
| Deixar o controller gerar e fazer backup manual da chave | Passo manual, fácil de esquecer                                            |
| Vault (o que eu uso no trabalho)                         | Licença BSL (não é mais open source); exige unseal e storage; horas a mais |
| OpenBao + External Secrets                               | Mesmo peso do Vault; fica como evolução                                    |
| External Secrets + Secret Manager                        | Serviço proprietário do GCP                                                |

## Consequências

- **A chave privada fica no state do Terraform.** Por isso o bucket do state é privado, versionado e com acesso uniforme. Quem lê o state pode decifrar os segredos. É o custo aceito.
- Rotação: gerar outro par (`terraform apply -replace=tls_private_key.sealed_secrets`) e cifrar de novo os segredos.

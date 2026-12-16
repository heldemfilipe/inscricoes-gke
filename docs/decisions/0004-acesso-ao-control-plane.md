# 0004 - Control plane pelo endpoint DNS com IAM

## Contexto

O control plane do GKE tem dois endpoints: um por IP, que só pode ser filtrado por CIDR, e um por DNS (`*.gke.goog`), que só aceita requisições autenticadas pelo IAM do Google.

## Decisão

- **Endpoint DNS ligado** (`allow_external_traffic = true`). `kubectl` e Terraform entram por ele com o token do `gcloud`.
- **Endpoint por IP fechado**: `master_authorized_networks_config` sem CIDRs, e sem liberar os IPs públicos do GCP.

## Por quê

- Com internet residencial o IP muda. Com allowlist por IP eu poderia ficar trancado para fora no meio da apresentação.
- A proteção vem da identidade (IAM), e não da origem da rede.
- Não existe kubeconfig com certificado nem token de longa duração no repositório.

## Consequências

- Para o kubectl, é preciso rodar `gcloud container clusters get-credentials ... --dns-endpoint` (`make creds`).
- Se alguém precisar do endpoint por IP, basta preencher `authorized_networks`.

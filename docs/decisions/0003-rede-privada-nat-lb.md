# 0003 - Nós privados, Cloud NAT e Network Load Balancer com IP fixo

## Decisão

- **VPC própria** (sem a `default`, que vem com regras de firewall amplas), VPC-native, com ranges secundários para pods e services.
- **Nós sem IP público**. A saída (para baixar imagens) passa pelo **Cloud NAT**. Ninguém de fora consegue abrir conexão com um nó.
- **Entrada única**: um IP externo reservado no Terraform → **Network Load Balancer L4** (criado pelo GKE para o Service `type: LoadBalancer` do Traefik) → Traefik → apps.
- **TLS no Traefik** com certificados do Let's Encrypt emitidos pelo cert-manager (HTTP-01).
- **Addon HttpLoadBalancing desligado**: não usamos Ingress do GCE.

## Por que L4 + Traefik, e não o Load Balancer HTTP(S) do Google (Gateway do GKE)

|                            | L4 + Traefik                         | LB L7 do Google                    |
|----------------------------|--------------------------------------|------------------------------------|
| Open source                | Traefik e cert-manager               | Proprietário                       |
| Métricas e traces da borda | Prometheus e OTLP nativos do Traefik | Cloud Monitoring                   |
| Certificado                | cert-manager (Let's Encrypt)         | Certificado gerenciado do Google   |
| Custo                      | 1 forwarding rule                    | forwarding rule e mais componentes |

## Por que IP reservado

O IP fica igual mesmo quando o cluster é recriado. O registro no DuckDNS é feito uma vez e continua válido.

## Consequências

- O Traefik vira ponto único de entrada. Ele roda com 2 réplicas, PDB e anti-afinidade.
- O ingress-nginx (o que eu uso no trabalho) foi descartado: o projeto foi aposentado em março de 2026.

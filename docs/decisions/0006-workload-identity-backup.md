# 0006 - Workload Identity direto na ServiceAccount para o backup

## Decisão

O backup do PostgreSQL (CloudNativePG + Barman Cloud Plugin) grava num bucket GCS. A permissão no bucket é dada **direto à ServiceAccount do Kubernetes** dos pods do banco:

```
principal://iam.googleapis.com/projects/<número>/locations/global/workloadIdentityPools/<projeto>.svc.id.goog/subject/ns/pretix/sa/pretix-db
```

Papéis só no bucket (não no projeto): `storage.objectAdmin` e `storage.legacyBucketReader`.

## Por quê

- **Sem chave JSON**: nada para vazar, rotacionar ou guardar em Secret.
- **Sem service account do Google intermediária** (o jeito antigo, com anotação na KSA e binding de `workloadIdentityUser`): menos peças.
- **Escopo mínimo**: só os pods do banco, no namespace `pretix`, alcançam esse bucket.

## Proteções em volta

- Nós com `workload_metadata_config = GKE_METADATA`: os pods não veem a identidade do nó.
- A service account dos nós tem só `roles/container.defaultNodeServiceAccount`, e não Editor.

## Consequências

- O nome do Cluster do CNPG (`pretix-db`) e o namespace (`pretix`) ficam fixos nas variáveis do Terraform. Se mudarem nos manifests, o backup perde a permissão.

# Bucket do backup do PostgreSQL (CloudNativePG + Barman Cloud Plugin).
#
# Workload Identity Federation for GKE: a permissão vai direto para a ServiceAccount do Kubernetes
# (namespace/nome), sem service account do Google intermediária e sem chave JSON. Só os pods do
# banco escrevem aqui. Um pod comprometido em outro namespace não tem acesso.

resource "google_storage_bucket" "backups" {
  name     = "${var.project_id}-pg-backups"
  location = var.region

  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  # Laboratório: o destroy leva os backups junto. Em produção seria false, com retenção bloqueada.
  force_destroy = true

  lifecycle_rule {
    condition {
      age = var.backup_retention_days
    }
    action {
      type = "Delete"
    }
  }
}

# Quem acessa o bucket: a ServiceAccount do Kubernetes (databases/<nome>, que o CNPG cria com o nome do
# Cluster) e o papel dela nos objetos.
# - pretix-db: o banco de verdade grava e apaga WAL e backups base
# - pretix-db-restauracao: o teste de restauração (testes/restauracao/) só lê; um erro no teste não
#   tem como apagar nem sobrescrever o backup do banco de verdade
locals {
  acesso_backup = {
    (var.db_cluster_name)         = "roles/storage.objectAdmin"
    (var.db_restore_cluster_name) = "roles/storage.objectViewer"
  }

  # O pool "<projeto>.svc.id.goog" só passa a existir quando o cluster é criado com Workload Identity.
  # Por isso o nome do pool vem do próprio cluster (e não de "${var.project_id}.svc.id.goog"): a
  # referência faz o Terraform esperar o cluster antes de criar as permissões. Sem ela, as permissões
  # rodavam em paralelo com o cluster e falhavam com "Identity Pool does not exist".
  backup_principal = {
    for sa, _ in local.acesso_backup : sa => join("/", [
      "principal://iam.googleapis.com/projects/${data.google_project.this.number}",
      "locations/global/workloadIdentityPools/${google_container_cluster.this.workload_identity_config[0].workload_pool}",
      "subject/ns/${var.db_namespace}/sa/${sa}",
    ])
  }
}

# Ler (e, para o banco, gravar e apagar) os objetos: WAL e backups base
resource "google_storage_bucket_iam_member" "db_objects" {
  for_each = local.acesso_backup

  bucket = google_storage_bucket.backups.name
  role   = each.value
  member = local.backup_principal[each.key]
}

# O barman-cloud consulta os metadados do bucket antes de ler ou gravar
resource "google_storage_bucket_iam_member" "db_bucket_read" {
  for_each = local.acesso_backup

  bucket = google_storage_bucket.backups.name
  role   = "roles/storage.legacyBucketReader"
  member = local.backup_principal[each.key]
}

# Os mesmos recursos de antes, que eram 4 blocos separados: o Terraform só renomeia no state, sem
# remover e recriar as permissões.
moved {
  from = google_storage_bucket_iam_member.db_objects
  to   = google_storage_bucket_iam_member.db_objects["pretix-db"]
}

moved {
  from = google_storage_bucket_iam_member.db_bucket_read
  to   = google_storage_bucket_iam_member.db_bucket_read["pretix-db"]
}

moved {
  from = google_storage_bucket_iam_member.db_restore_objects
  to   = google_storage_bucket_iam_member.db_objects["pretix-db-restauracao"]
}

moved {
  from = google_storage_bucket_iam_member.db_restore_bucket_read
  to   = google_storage_bucket_iam_member.db_bucket_read["pretix-db-restauracao"]
}

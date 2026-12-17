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

# O pool "<projeto>.svc.id.goog" só passa a existir quando o cluster é criado com Workload Identity.
# Por isso o nome do pool vem do próprio cluster (e não de "${var.project_id}.svc.id.goog"): a
# referência faz o Terraform esperar o cluster antes de criar as permissões. Sem ela, as duas
# permissões abaixo rodavam em paralelo com o cluster e falhavam com "Identity Pool does not exist".
locals {
  db_principal = join("/", [
    "principal://iam.googleapis.com/projects/${data.google_project.this.number}",
    "locations/global/workloadIdentityPools/${google_container_cluster.this.workload_identity_config[0].workload_pool}",
    "subject/ns/${var.db_namespace}/sa/${var.db_cluster_name}",
  ])
}

# Ler, gravar e apagar objetos (WAL e base backups)
resource "google_storage_bucket_iam_member" "db_objects" {
  bucket = google_storage_bucket.backups.name
  role   = "roles/storage.objectAdmin"
  member = local.db_principal
}

# O barman-cloud consulta os metadados do bucket antes de gravar
resource "google_storage_bucket_iam_member" "db_bucket_read" {
  bucket = google_storage_bucket.backups.name
  role   = "roles/storage.legacyBucketReader"
  member = local.db_principal
}

# Teste de restauração (testes/restauracao/): o Cluster temporário pretix-db-restauracao lê o
# backup para criar um banco novo. Só leitura: ele não consegue apagar nem sobrescrever o backup
# do banco de verdade.
locals {
  db_restore_principal = join("/", [
    "principal://iam.googleapis.com/projects/${data.google_project.this.number}",
    "locations/global/workloadIdentityPools/${google_container_cluster.this.workload_identity_config[0].workload_pool}",
    "subject/ns/${var.db_namespace}/sa/${var.db_restore_cluster_name}",
  ])
}

resource "google_storage_bucket_iam_member" "db_restore_objects" {
  bucket = google_storage_bucket.backups.name
  role   = "roles/storage.objectViewer"
  member = local.db_restore_principal
}

resource "google_storage_bucket_iam_member" "db_restore_bucket_read" {
  bucket = google_storage_bucket.backups.name
  role   = "roles/storage.legacyBucketReader"
  member = local.db_restore_principal
}

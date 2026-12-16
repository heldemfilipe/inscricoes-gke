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

locals {
  db_principal = join("/", [
    "principal://iam.googleapis.com/projects/${data.google_project.this.number}",
    "locations/global/workloadIdentityPools/${var.project_id}.svc.id.goog",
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

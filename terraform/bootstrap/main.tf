# Camada bootstrap: o que precisa existir antes do cluster e continua vivo quando ele é destruído.
# Ela cobre APIs, bucket de state, alerta de orçamento e a chave do Sealed Secrets.

locals {
  apis = [
    "compute.googleapis.com",
    "container.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "cloudresourcemanager.googleapis.com",
    "serviceusage.googleapis.com",
    "storage.googleapis.com",
    "billingbudgets.googleapis.com",
    "logging.googleapis.com",
    "monitoring.googleapis.com",
    # Desligamento noturno dos nós (terraform/infra/agendamento.tf)
    "workflows.googleapis.com",
    "workflowexecutions.googleapis.com",
    "cloudscheduler.googleapis.com",
  ]
}

resource "google_project_service" "apis" {
  for_each = toset(local.apis)

  service = each.value
  # Desligar a API no destroy apagaria recursos de outras camadas: as APIs ficam ligadas.
  disable_on_destroy = false
}

# --- Bucket do state -----------------------------------------------------------------------------
# Problema do ovo e da galinha: o state precisa de um bucket, e o bucket seria criado pelo Terraform.
# Solução: o "make state-bucket" cria o bucket com gcloud, e este bloco o adota no state.

import {
  to = google_storage_bucket.tfstate
  id = "${var.project_id}-tfstate"
}

resource "google_storage_bucket" "tfstate" {
  name     = "${var.project_id}-tfstate"
  location = var.region

  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  # O versionamento permite voltar um state corrompido para a versão anterior.
  versioning {
    enabled = true
  }

  lifecycle_rule {
    condition {
      num_newer_versions = 10
      with_state         = "ARCHIVED"
    }
    action {
      type = "Delete"
    }
  }

  lifecycle {
    prevent_destroy = true
  }
}

locals {
  labels = {
    projeto    = "inscricoes-gke"
    gerenciado = "terraform"
  }
}

data "google_project" "this" {
  project_id = var.project_id
}

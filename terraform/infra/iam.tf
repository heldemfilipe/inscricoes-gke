# Service account própria dos nós.
#
# O padrão do GKE seria a "Compute Engine default service account", que tem papel de Editor no
# projeto inteiro: qualquer pod que alcançasse o metadata do nó herdaria esse poder. Aqui o nó só
# escreve logs e métricas do sistema, e os pods nem veem essa conta (GKE_METADATA, em gke.tf).

resource "google_service_account" "nodes" {
  account_id   = "${var.cluster_name}-nodes"
  display_name = "Nós do GKE ${var.cluster_name}"
}

resource "google_project_iam_member" "nodes" {
  project = var.project_id
  role    = "roles/container.defaultNodeServiceAccount"
  member  = "serviceAccount:${google_service_account.nodes.email}"
}

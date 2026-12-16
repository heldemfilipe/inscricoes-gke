variable "project_id" {
  description = "ID do projeto no GCP"
  type        = string
}

variable "state_bucket" {
  description = "Bucket do state, onde estão os outputs das camadas bootstrap e infra"
  type        = string
}

variable "domain" {
  description = "Domínio base (DuckDNS). O Argo CD fica em argocd.<domain>"
  type        = string
}

variable "repo_url" {
  description = "URL do repositório Git público que o Argo CD acompanha"
  type        = string
}

variable "target_revision" {
  description = "Branch, tag ou commit que o Argo CD aplica"
  type        = string
  default     = "main"
}

variable "argocd_chart_version" {
  description = "Versão do chart argo-cd (argo-helm)"
  type        = string
  default     = "10.20.12"
}

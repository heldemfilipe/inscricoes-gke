variable "project_id" {
  description = "ID do projeto no GCP"
  type        = string
}

variable "region" {
  description = "Região da rede, do NAT, do IP e do bucket de backup"
  type        = string
  default     = "us-central1"
}

variable "zone" {
  description = "Zona do cluster (cluster zonal: a taxa de gestão entra no free tier do GKE)"
  type        = string
  default     = "us-central1-a"
}

variable "cluster_name" {
  description = "Nome do cluster GKE"
  type        = string
  default     = "igreja"
}

variable "machine_type" {
  description = "Tipo de máquina dos nós"
  type        = string
  default     = "e2-standard-2"
}

variable "node_min" {
  description = "Mínimo de nós (o autoscaler não desce abaixo disso)"
  type        = number
  default     = 3
}

variable "node_max" {
  description = "Máximo de nós (4 x 2 vCPU cabem no limite de vCPUs do trial)"
  type        = number
  default     = 4
}

variable "authorized_networks" {
  description = <<-EOT
    CIDRs liberados no endpoint por IP do control plane. Vazio = ninguém de fora chega pelo IP;
    o acesso é pelo endpoint DNS, autenticado por IAM (veja gke.tf).
  EOT
  type = list(object({
    cidr = string
    name = string
  }))
  default = []
}

variable "deletion_protection" {
  description = "Proteção contra destroy do cluster. Desligada: é um laboratório que sobe e desce"
  type        = bool
  default     = false
}

variable "db_namespace" {
  description = "Namespace do Cluster do CloudNativePG (recebe acesso ao bucket de backup)"
  type        = string
  default     = "databases"
}

variable "db_cluster_name" {
  description = "Nome do Cluster do CloudNativePG, que também é o nome da ServiceAccount dos pods do banco"
  type        = string
  default     = "pretix-db"
}

variable "db_restore_cluster_name" {
  description = "Nome do Cluster temporário do teste de restauração (só lê o bucket de backup)"
  type        = string
  default     = "pretix-db-restauracao"
}

variable "backup_retention_days" {
  description = "Dias até o bucket apagar os objetos de backup"
  type        = number
  default     = 14
}

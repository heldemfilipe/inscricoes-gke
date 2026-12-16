terraform {
  required_version = ">= 1.17"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.3"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.6"
    }
  }

  backend "gcs" {
    prefix = "platform"
  }
}

provider "google" {
  project = var.project_id
}

# Os providers falam com o cluster pelo endpoint DNS, autenticados pelo token do gcloud
# (Application Default Credentials). Não existe kubeconfig nem certificado no repositório.
data "google_client_config" "this" {}

locals {
  cluster_host = "https://${data.terraform_remote_state.infra.outputs.cluster_dns_endpoint}"
}

provider "kubernetes" {
  host  = local.cluster_host
  token = data.google_client_config.this.access_token
}

provider "helm" {
  # Configuração e cache de repositórios Helm próprios do projeto, fora do Helm global da máquina.
  # Sem isso o provider lê o ~/.config/helm da pessoa: um repositório registrado lá com cache
  # apagado (pasta Temp limpa) quebra o apply com "no cached repo found".
  repository_config_path = "${path.module}/.helm/repositories.yaml"
  repository_cache       = "${path.module}/.helm/cache"

  kubernetes = {
    host  = local.cluster_host
    token = data.google_client_config.this.access_token
  }
}

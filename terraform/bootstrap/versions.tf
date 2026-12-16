terraform {
  required_version = ">= 1.17"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.4"
    }
  }

  # O bucket vem do "make state-bucket" (gcloud) e é importado abaixo, em main.tf.
  # O nome do bucket entra no init: -backend-config="bucket=<projeto>-tfstate".
  backend "gcs" {
    prefix = "bootstrap"
  }
}

provider "google" {
  project = var.project_id
  region  = var.region

  # A API de orçamentos cobra a cota do projeto informado aqui, e não do projeto do gcloud.
  user_project_override = true
  billing_project       = var.project_id
}

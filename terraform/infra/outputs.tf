output "cluster_name" {
  value = google_container_cluster.this.name
}

output "cluster_location" {
  value = google_container_cluster.this.location
}

output "cluster_dns_endpoint" {
  description = "Endpoint DNS do control plane (autenticado por IAM)"
  value       = google_container_cluster.this.control_plane_endpoints_config[0].dns_endpoint_config[0].endpoint
}

output "ingress_ip" {
  description = "IP fixo do Load Balancer: aponte o DuckDNS para ele"
  value       = google_compute_address.ingress.address
}

output "backup_bucket" {
  value = google_storage_bucket.backups.name
}

output "get_credentials" {
  description = "Comando para configurar o kubectl"
  value       = "gcloud container clusters get-credentials ${google_container_cluster.this.name} --location ${google_container_cluster.this.location} --project ${var.project_id} --dns-endpoint"
}

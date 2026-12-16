output "state_bucket" {
  description = "Bucket do state das camadas infra e platform"
  value       = google_storage_bucket.tfstate.name
}

output "sealed_secrets_cert_pem" {
  description = "Certificado público: o kubeseal usa para cifrar (make seal), sem precisar do cluster"
  value       = tls_self_signed_cert.sealed_secrets.cert_pem
}

output "sealed_secrets_key_pem" {
  description = "Chave privada do controller do Sealed Secrets"
  value       = tls_private_key.sealed_secrets.private_key_pem
  sensitive   = true
}

# Chave do Sealed Secrets gerada aqui, e não pelo controller.
#
# Por padrão o controller gera a própria chave ao subir. Se o cluster for destruído, a chave some
# e os SealedSecrets que estão no Git não podem mais ser decifrados. Como esta camada sobrevive ao
# "make down", o cluster recriado recebe a mesma chave (camada platform) e tudo volta a funcionar.
#
# Custo da escolha: a chave privada fica no state, no bucket privado e com acesso uniforme.
# Quem lê o state lê os segredos. Fica registrado em docs/decisions/0005.

resource "tls_private_key" "sealed_secrets" {
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "tls_self_signed_cert" "sealed_secrets" {
  private_key_pem = tls_private_key.sealed_secrets.private_key_pem

  # Mesmo sujeito que o controller usa quando gera a própria chave
  subject {
    common_name  = "sealed-secret"
    organization = "sealed-secret"
  }

  validity_period_hours = 24 * 365 * 5

  allowed_uses = [
    "key_encipherment",
    "digital_signature",
  ]
}

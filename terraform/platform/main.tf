# Camada platform: o mínimo para o GitOps assumir.
# O Terraform instala o Argo CD e uma Application raiz; daqui em diante tudo vem do Git (gitops/).

data "terraform_remote_state" "bootstrap" {
  backend = "gcs"
  config = {
    bucket = var.state_bucket
    prefix = "bootstrap"
  }
}

data "terraform_remote_state" "infra" {
  backend = "gcs"
  config = {
    bucket = var.state_bucket
    prefix = "infra"
  }
}

# --- Chave do Sealed Secrets --------------------------------------------------------------------
# Criada antes do controller (que vem pelo Argo CD). Com a label "active", o controller adota esta
# chave em vez de gerar uma nova. Veja terraform/bootstrap/sealed_secrets.tf.

# Namespace dos serviços de plataforma. Criado aqui porque a chave precisa existir nele antes do
# controller subir; as Applications do Argo CD só o reaproveitam (CreateNamespace não recria).
resource "kubernetes_namespace_v1" "services" {
  metadata {
    name = "services"
  }
}

resource "kubernetes_secret_v1" "sealed_secrets_key" {
  metadata {
    name      = "sealed-secrets-bootstrap-key"
    namespace = kubernetes_namespace_v1.services.metadata[0].name
    labels = {
      "sealedsecrets.bitnami.com/sealed-secrets-key" = "active"
    }
  }

  type = "kubernetes.io/tls"

  data = {
    "tls.crt" = data.terraform_remote_state.bootstrap.outputs.sealed_secrets_cert_pem
    "tls.key" = data.terraform_remote_state.bootstrap.outputs.sealed_secrets_key_pem
  }
}

# --- Argo CD ------------------------------------------------------------------------------------

resource "helm_release" "argocd" {
  name             = "argocd"
  namespace        = "argocd"
  create_namespace = true
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = var.argocd_chart_version
  timeout          = 600

  values = [templatefile("${path.module}/values/argocd.yaml", {
    domain = var.domain
  })]
}

# A Application raiz (padrão app-of-apps) aponta para gitops/apps. Ela vem de um chart local em
# vez de kubernetes_manifest: o kubernetes_manifest exige o CRD da Application já no plan, e o CRD
# só existe depois que o Argo CD é instalado.
resource "helm_release" "root" {
  name      = "root"
  namespace = "argocd"
  chart     = "${path.module}/charts/root"

  values = [yamlencode({
    repoURL        = var.repo_url
    targetRevision = var.target_revision
    domain         = var.domain
    ingressIP      = data.terraform_remote_state.infra.outputs.ingress_ip
    backupBucket   = data.terraform_remote_state.infra.outputs.backup_bucket
  })]

  depends_on = [helm_release.argocd, kubernetes_secret_v1.sealed_secrets_key]
}

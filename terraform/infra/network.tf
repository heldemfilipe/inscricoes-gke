# Rede própria (sem a VPC "default", que vem com regras de firewall abertas demais).
#
# Faixas:
#   10.10.0.0/20  nós (até ~4 mil IPs)
#   10.20.0.0/16  pods (range secundário, VPC-native: cada pod tem IP roteável na VPC)
#   10.30.0.0/20  services (range secundário)

resource "google_compute_network" "this" {
  name                    = "${var.cluster_name}-vpc"
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"
}

resource "google_compute_subnetwork" "nodes" {
  name          = "${var.cluster_name}-nodes"
  network       = google_compute_network.this.id
  region        = var.region
  ip_cidr_range = "10.10.0.0/20"

  # Os nós não têm IP público: chegam às APIs do Google (GCS, Artifact Registry) por rota interna
  private_ip_google_access = true

  secondary_ip_range {
    range_name    = "pods"
    ip_cidr_range = "10.20.0.0/16"
  }

  secondary_ip_range {
    range_name    = "services"
    ip_cidr_range = "10.30.0.0/20"
  }

  # Flow logs ficam desligados: custam e não entram na stack open source de observabilidade
}

# --- Saída para a internet ----------------------------------------------------------------------
# Nós privados precisam baixar imagens do Docker Hub, quay.io e ghcr.io; o Cloud NAT faz essa
# saída sem dar IP público a nenhum nó. Nada de fora consegue iniciar conexão com eles.

resource "google_compute_router" "this" {
  name    = "${var.cluster_name}-router"
  network = google_compute_network.this.id
  region  = var.region
}

resource "google_compute_router_nat" "this" {
  name                               = "${var.cluster_name}-nat"
  router                             = google_compute_router.this.name
  region                             = var.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"

  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}

# --- Entrada ------------------------------------------------------------------------------------
# IP fixo do Load Balancer. O Service do Traefik (type LoadBalancer) pede este IP, e o GKE cria o
# Network Load Balancer (L4) com ele. Por ser reservado, o IP não muda quando o cluster é recriado,
# e o registro no DuckDNS é feito uma vez só.

resource "google_compute_address" "ingress" {
  name         = "${var.cluster_name}-ingress"
  region       = var.region
  address_type = "EXTERNAL"
  network_tier = "PREMIUM"
}

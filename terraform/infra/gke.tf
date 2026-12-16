# GKE Standard zonal.
#
# - Zonal: a taxa de gestão de 1 cluster zonal entra no free tier do GKE. Um cluster regional
#   teria o control plane em 3 zonas, mas seria cobrado.
# - Standard, não Autopilot: controle dos nós (spot, tamanho, DaemonSets do Alloy) e custo previsível.
# - O node pool padrão é apagado logo após a criação e substituído pelo pool "spot" abaixo, que
#   tem a configuração completa (no pool padrão, qualquer mudança recriaria o cluster inteiro).

resource "google_container_cluster" "this" {
  name     = var.cluster_name
  location = var.zone

  network    = google_compute_network.this.id
  subnetwork = google_compute_subnetwork.nodes.id

  remove_default_node_pool = true
  initial_node_count       = 1
  deletion_protection      = var.deletion_protection

  # Upgrades automáticos de control plane e nós no canal REGULAR (versões já testadas no RAPID)
  release_channel {
    channel = "REGULAR"
  }

  networking_mode = "VPC_NATIVE"
  ip_allocation_policy {
    cluster_secondary_range_name  = "pods"
    services_secondary_range_name = "services"
  }

  # Dataplane V2 (eBPF/Cilium): aplica NetworkPolicy sem instalar Calico
  datapath_provider = "ADVANCED_DATAPATH"

  # Nós sem IP público
  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = false
  }

  # Acesso ao control plane:
  # - endpoint DNS: autenticado por IAM, funciona de qualquer rede (o IP de casa pode mudar à vontade)
  # - endpoint por IP: só para os CIDRs de var.authorized_networks (vazio por padrão)
  control_plane_endpoints_config {
    dns_endpoint_config {
      allow_external_traffic = true
    }
  }

  master_authorized_networks_config {
    gcp_public_cidrs_access_enabled = false

    dynamic "cidr_blocks" {
      for_each = var.authorized_networks
      content {
        cidr_block   = cidr_blocks.value.cidr
        display_name = cidr_blocks.value.name
      }
    }
  }

  # Workload Identity: pods recebem identidade do Google pela ServiceAccount do Kubernetes,
  # sem chave JSON (usado pelo backup do banco, em backup.tf)
  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }

  addons_config {
    # A entrada é Traefik + Network LB (Service type LoadBalancer); o Ingress do GCE não é usado
    http_load_balancing {
      disabled = true
    }
    horizontal_pod_autoscaling {
      disabled = false
    }
  }

  # A observabilidade das aplicações é open source (Prometheus, Loki, Tempo).
  # Para o Google só vão os logs e métricas dos componentes do próprio GKE, que cabem na cota
  # gratuita e ajudam a diagnosticar problemas do control plane.
  logging_config {
    enable_components = ["SYSTEM_COMPONENTS"]
  }
  monitoring_config {
    enable_components = ["SYSTEM_COMPONENTS"]
    managed_prometheus {
      enabled = false
    }
  }

  # Postura de segurança básica (gratuita): auditoria de configuração dos workloads
  security_posture_config {
    mode               = "BASIC"
    vulnerability_mode = "VULNERABILITY_DISABLED"
  }

  # Janela de manutenção às 06:00 UTC (03:00 em Brasília), fora do horário dos cultos e eventos
  maintenance_policy {
    daily_maintenance_window {
      start_time = "06:00"
    }
  }

  # Configuração do pool temporário (apagado em seguida). Sem isso ele subiria com a conta
  # default do Compute Engine, que é Editor no projeto.
  node_config {
    service_account = google_service_account.nodes.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]
    spot            = true

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }
  }

  lifecycle {
    ignore_changes = [node_config]
  }

  depends_on = [google_project_iam_member.nodes]
}

# --- Pool de nós spot ---------------------------------------------------------------------------
# Spot: 60% a 90% mais barato, mas o Google pode retomar o nó com 30 s de aviso.
# Com 3 nós, réplicas espalhadas, PDB e o banco com réplica, a perda de um nó vira um experimento
# de resiliência (docs/experimentos), e não uma queda.

resource "google_container_node_pool" "spot" {
  name     = "spot"
  cluster  = google_container_cluster.this.id
  location = var.zone

  initial_node_count = var.node_min

  autoscaling {
    min_node_count = var.node_min
    max_node_count = var.node_max
    # Para spot, ANY pega a capacidade disponível em vez de forçar equilíbrio
    location_policy = "ANY"
  }

  management {
    auto_repair  = true
    auto_upgrade = true
  }

  # Sem nó extra durante upgrade (surge 0): não estoura o limite de vCPUs do trial.
  # Um nó por vez sai, e os PDBs seguram as réplicas.
  upgrade_settings {
    strategy        = "SURGE"
    max_surge       = 0
    max_unavailable = 1
  }

  node_config {
    machine_type = var.machine_type
    spot         = true
    image_type   = "COS_CONTAINERD"
    disk_type    = "pd-balanced"
    disk_size_gb = 30

    service_account = google_service_account.nodes.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]

    # Pods veem só o metadata server do GKE (Workload Identity), nunca a conta do nó
    workload_metadata_config {
      mode = "GKE_METADATA"
    }

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }

    metadata = {
      disable-legacy-endpoints = "true"
    }

    labels = {
      pool = "spot"
    }

    resource_labels = local.labels
  }

  lifecycle {
    ignore_changes = [initial_node_count]
  }
}

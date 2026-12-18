# Desligamento noturno dos nós: das 22h00 às 06h30 (horário de Brasília) o pool fica com 0 nós.
#
# O pool tem autoscaling com mínimo de 3, então só mudar o tamanho para 0 não basta: o autoscaler
# religaria. O Workflow faz as operações em ordem, esperando cada uma terminar (o GKE só aceita
# uma operação por vez no cluster):
#   22h00  desliga o autoscaling → espera 2 min → tamanho 0 → confere se o grupo chegou a 0
#   06h30  tamanho 3 → religa o autoscaling (3 a 4), igual ao declarado em gke.tf
#
# Por que esperar e conferir (17/12/2026): o GKE responde que desligou o autoscaling, mas o
# cluster-autoscaler ainda fica ativo por alguns segundos. Os pods dos nós drenados ficaram sem lugar,
# e ele criou 2 nós novos; o Workflow terminou SUCCEEDED com o pool em 2. Agora, se sobrar nó, ele
# zera de novo (até 3 vezes) e, no fim, falha em vez de dizer que deu certo.
#
# O último nó pode levar até 1 hora para sair: a réplica do Traefik que sobra não tem para onde ir
# (o PDB exige 1 disponível), e o GKE respeita o PDB por até 1 hora antes de remover o nó.
#
# Durante a noite ficam fora: Pretix, Argo CD, Grafana e os alertas. Continuam cobrando: Load
# Balancer, IP fixo, discos e a taxa do cluster (coberta pelo free tier zonal). Economia: cerca de 35%
# do custo dos nós. Para ligar ou desligar fora do horário: make nos-ligar / make nos-desligar.
#
# Atenção: um "make infra" à noite religa o autoscaling (o Terraform volta ao declarado) e os nós sobem.

locals {
  pool_id = "projects/${var.project_id}/locations/${var.zone}/clusters/${google_container_cluster.this.name}/nodePools/${google_container_node_pool.spot.name}"

  horarios = {
    "desligar-nos-22h" = { cron = "0 22 * * *", acao = "desligar" }
    "ligar-nos-06h30"  = { cron = "30 6 * * *", acao = "ligar" }
  }
}

# --- Quem executa: service account com o mínimo para redimensionar o cluster ----------------------

resource "google_service_account" "agendador" {
  account_id   = "agendador-nos"
  display_name = "Liga e desliga os nos do cluster ${var.cluster_name} no horario"
}

# Papel próprio, em vez de roles/container.clusterAdmin: só ler o cluster, alterá-lo e acompanhar a
# operação. Não lê Secrets nem nada dentro do Kubernetes.
resource "google_project_iam_custom_role" "agendador" {
  role_id     = "agendadorNos"
  title       = "Agendador dos nos"
  description = "Redimensiona o node pool, liga ou desliga o autoscaling e confere o numero de nos"
  permissions = [
    "container.clusters.get",
    "container.clusters.update",
    "container.operations.get",
    # Conferir se o grupo de instâncias do pool chegou mesmo a 0 nós
    "compute.instanceGroupManagers.get",
  ]
}

resource "google_project_iam_member" "agendador_cluster" {
  project = var.project_id
  role    = google_project_iam_custom_role.agendador.name
  member  = "serviceAccount:${google_service_account.agendador.email}"
}

# O Cloud Scheduler usa a mesma conta para iniciar o Workflow
resource "google_project_iam_member" "agendador_workflow" {
  project = var.project_id
  role    = "roles/workflows.invoker"
  member  = "serviceAccount:${google_service_account.agendador.email}"
}

# --- O que fazer: Workflow com a ação "ligar" ou "desligar" ---------------------------------------
# $${...} é expressão do Workflows; o $$ impede o Terraform de interpretar.

resource "google_workflows_workflow" "liga_desliga" {
  name            = "liga-desliga-nos"
  region          = var.region
  description     = "Liga ou desliga os nos do cluster ${var.cluster_name}. Argumento: {\"acao\": \"ligar\"} ou {\"acao\": \"desligar\"}"
  service_account = google_service_account.agendador.id
  labels          = local.labels
  call_log_level  = "LOG_ERRORS_ONLY"

  # O provider protege o Workflow por padrão, e o make down parava aqui. Segue a mesma variável do cluster.
  deletion_protection = var.deletion_protection

  source_contents = <<-YAML
    main:
      params: [args]
      steps:
        - escolher:
            switch:
              - condition: $${args.acao == "desligar"}
                next: desligar_autoscaling
              - condition: $${args.acao == "ligar"}
                next: ligar_nos
            next: acao_invalida

        - desligar_autoscaling:
            call: googleapis.container.v1.projects.locations.clusters.nodePools.setAutoscaling
            args:
              name: ${local.pool_id}
              body:
                autoscaling:
                  enabled: false
        # O autoscaler leva alguns segundos para parar de fato, mesmo com a operação concluída
        - esperar_autoscaler:
            call: sys.sleep
            args:
              seconds: 120
        - preparar:
            assign:
              - tentativa: 0
        - zerar_pool:
            call: googleapis.container.v1.projects.locations.clusters.nodePools.setSize
            args:
              name: ${local.pool_id}
              body:
                nodeCount: 0
              # Até 1 hora de PDB no último nó, mais folga (o padrão do conector é 30 min)
              connector_params:
                timeout: 4500
        - ler_pool:
            call: googleapis.container.v1.projects.locations.clusters.nodePools.get
            args:
              name: ${local.pool_id}
            result: pool
        - achar_grupo_de_instancias:
            assign:
              - tentativa: $${tentativa + 1}
              - partes: $${text.split(pool.instanceGroupUrls[0], "/")}
              - nome_do_grupo: $${partes[len(partes) - 1]}
        - contar_nos:
            call: googleapis.compute.v1.instanceGroupManagers.get
            args:
              project: ${var.project_id}
              zone: ${var.zone}
              instanceGroupManager: $${nome_do_grupo}
            result: grupo
        - conferir:
            switch:
              - condition: $${grupo.targetSize == 0}
                next: end
              - condition: $${tentativa < 3}
                next: esperar_nova_tentativa
            next: sobrou_no
        - esperar_nova_tentativa:
            call: sys.sleep
            args:
              seconds: 60
            next: zerar_pool
        - sobrou_no:
            raise: $${"o pool ainda tem " + string(grupo.targetSize) + " nos depois de " + string(tentativa) + " tentativas"}

        - ligar_nos:
            call: googleapis.container.v1.projects.locations.clusters.nodePools.setSize
            args:
              name: ${local.pool_id}
              body:
                nodeCount: ${var.node_min}
        - ligar_autoscaling:
            call: googleapis.container.v1.projects.locations.clusters.nodePools.setAutoscaling
            args:
              name: ${local.pool_id}
              body:
                autoscaling:
                  enabled: true
                  minNodeCount: ${var.node_min}
                  maxNodeCount: ${var.node_max}
                  locationPolicy: ANY
            next: end

        - acao_invalida:
            raise: 'acao deve ser "ligar" ou "desligar"'
  YAML
}

# --- Quando: dois horários, no fuso de Brasília ---------------------------------------------------

resource "google_cloud_scheduler_job" "nos" {
  for_each = local.horarios

  name        = each.key
  region      = var.region
  description = "Executa liga-desliga-nos com a acao ${each.value.acao}"
  schedule    = each.value.cron
  time_zone   = "America/Sao_Paulo"

  retry_config {
    retry_count = 2
  }

  http_target {
    http_method = "POST"
    uri         = "https://workflowexecutions.googleapis.com/v1/${google_workflows_workflow.liga_desliga.id}/executions"
    body        = base64encode(jsonencode({ argument = jsonencode({ acao = each.value.acao }) }))
    headers     = { "Content-Type" = "application/json" }

    oauth_token {
      service_account_email = google_service_account.agendador.email
      scope                 = "https://www.googleapis.com/auth/cloud-platform"
    }
  }
}

# Alerta de orçamento: avisa por e-mail os administradores da conta de faturamento.
# Ele não bloqueia gastos (o GCP não tem teto rígido); serve para ninguém esquecer o cluster ligado.

data "google_project" "this" {
  project_id = var.project_id
}

resource "google_billing_budget" "this" {
  billing_account = var.billing_account_id
  display_name    = "${var.project_id}-orcamento"

  budget_filter {
    projects = ["projects/${data.google_project.this.number}"]
  }

  amount {
    specified_amount {
      # Sem currency_code o GCP usa a moeda da conta de faturamento (BRL ou USD).
      units = tostring(var.budget_amount)
    }
  }

  threshold_rules {
    threshold_percent = 0.25
  }
  threshold_rules {
    threshold_percent = 0.5
  }
  threshold_rules {
    threshold_percent = 0.9
  }
  threshold_rules {
    threshold_percent = 1.0
    spend_basis       = "FORECASTED_SPEND"
  }

  depends_on = [google_project_service.apis]
}

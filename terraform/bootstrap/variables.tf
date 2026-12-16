variable "project_id" {
  description = "ID do projeto no GCP"
  type        = string
}

variable "region" {
  description = "Região do bucket de state"
  type        = string
  default     = "us-central1"
}

variable "billing_account_id" {
  description = "Conta de faturamento (XXXXXX-XXXXXX-XXXXXX) onde fica o alerta de orçamento"
  type        = string
}

variable "budget_amount" {
  description = "Valor do orçamento mensal, na moeda da conta de faturamento"
  type        = number
  default     = 300
}

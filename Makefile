SHELL := bash
.ONESHELL:
.SHELLFLAGS := -eu -o pipefail -c

# Configuração local (fora do Git). Modelo: config.mk.example
-include config.mk

STATE_BUCKET := $(PROJECT_ID)-tfstate
TF_INIT       = terraform init -input=false -reconfigure -backend-config="bucket=$(STATE_BUCKET)"
# Aplica a camada com o nome do alvo (make infra → terraform/infra)
TF_APPLY      = cd terraform/$@ && $(TF_INIT) && terraform apply
LAYERS       := bootstrap infra platform

export TF_VAR_project_id         = $(PROJECT_ID)
export TF_VAR_region             = $(REGION)
export TF_VAR_zone               = $(ZONE)
export TF_VAR_billing_account_id = $(BILLING_ACCOUNT)
export TF_VAR_budget_amount      = $(BUDGET_AMOUNT)
export TF_VAR_state_bucket       = $(STATE_BUCKET)
export TF_VAR_domain             = $(DOMAIN)
export TF_VAR_repo_url           = $(REPO_URL)

.PHONY: help check-config gcp-login state-bucket bootstrap infra platform up creds down \
        validate lint scan seal-cert seal-db seal-grafana seal-alertas nos-desligar nos-ligar ip \
        evento-teste carga render

help: ## Lista os alvos
	@grep -hE '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-14s %s\n", $$1, $$2}'

check-config:
	@test -n "$(PROJECT_ID)" || { echo "Crie o config.mk a partir do config.mk.example"; exit 1; }

# --- Preparação (uma vez) -----------------------------------------------------------------------

gcp-login: ## Login no gcloud e nas Application Default Credentials (usadas pelo Terraform)
	gcloud auth login
	gcloud auth application-default login
	gcloud config set project $(PROJECT_ID)
	gcloud auth application-default set-quota-project $(PROJECT_ID)

state-bucket: check-config ## Cria o bucket do state (depois o bootstrap o adota com import)
	if gcloud storage buckets describe gs://$(STATE_BUCKET) >/dev/null 2>&1; then
	  echo "Bucket gs://$(STATE_BUCKET) já existe"
	else
	  gcloud storage buckets create gs://$(STATE_BUCKET) --project $(PROJECT_ID) --location $(REGION) \
	    --uniform-bucket-level-access --public-access-prevention
	  gcloud storage buckets update gs://$(STATE_BUCKET) --versioning
	fi

# --- Camadas ------------------------------------------------------------------------------------

bootstrap: check-config ## APIs, bucket do state, orçamento, chave do Sealed Secrets
	$(TF_APPLY)

infra: check-config ## Rede, NAT, GKE, IAM, IP do Load Balancer, bucket de backup
	$(TF_APPLY)

platform: check-config ## Argo CD e a Application raiz (o resto vem do Git)
	$(TF_APPLY)

up: state-bucket bootstrap infra creds platform ## Sobe tudo, na ordem
	@echo "IP do Load Balancer (aponte o DuckDNS para ele): $$(cd terraform/infra && terraform output -raw ingress_ip)"

creds: check-config ## Configura o kubectl pelo endpoint DNS do control plane
	cd terraform/infra && eval "$$(terraform output -raw get_credentials)"

# Desligamento noturno (terraform/infra/agendamento.tf): o mesmo Workflow do agendamento, na hora que
# você quiser. Espera terminar: desligar leva uns 2 minutos; ligar, uns 5 até os pods voltarem.
NOS = gcloud workflows run liga-desliga-nos --project=$(PROJECT_ID) --location=$(REGION) --data='{"acao":"$(1)"}'

nos-desligar: check-config ## Desliga os nós agora (o agendamento religa às 06h30)
	$(call NOS,desligar)

nos-ligar: check-config ## Liga os nós agora (o agendamento desliga às 22h00)
	$(call NOS,ligar)

evento-teste: ## Cria o evento de teste /igreja-teste/retiro-2027/ (300 vagas, PIX fictício, modo de teste)
	kubectl -n applications exec -i deploy/pretix -c cron -- pretix shell < testes/evento-de-teste.py

carga: check-config ## Teste de carga da abertura das inscrições (k6, até 100 usuários, 8 min)
	k6 run -e URL=https://inscricoes.$(DOMAIN)/igreja-teste/retiro-2027 testes/carga/abertura-inscricoes.js

ip: ## Mostra o IP fixo do Load Balancer
	@cd terraform/infra && terraform output -raw ingress_ip; echo

# Ordem do destroy:
# 1. Apaga a Application raiz. O finalizer faz o Argo CD remover tudo, inclusive o Service
#    LoadBalancer, o que libera a forwarding rule no GCP.
# 2. Apaga PVCs que sobraram (StatefulSets não removem os seus), senão os discos ficam cobrando.
# 3. Destrói platform e infra. O bootstrap fica: guarda o state e a chave do Sealed Secrets.
down: check-config creds ## Destrói cluster e rede sem deixar recursos órfãos (o bootstrap fica)
	# creds antes: os deletes abaixo valem para o contexto ativo, que precisa ser este cluster
	kubectl -n argocd delete application root --ignore-not-found --wait=true --timeout=10m
	kubectl delete pvc --all --all-namespaces --wait=true --timeout=5m
	cd terraform/platform && $(TF_INIT) && terraform destroy
	cd ../infra && $(TF_INIT) && terraform destroy

# --- Qualidade (offline, sem GCP) ---------------------------------------------------------------

validate: ## fmt, init sem backend e validate nas três camadas
	terraform fmt -check -recursive terraform
	for l in $(LAYERS); do
	  echo "== $$l"
	  (cd terraform/$$l && terraform init -backend=false -input=false >/dev/null && terraform validate)
	done

lint: ## tflint com o ruleset do Google
	tflint --init --config "$(CURDIR)/.tflint.hcl"
	for l in $(LAYERS); do
	  echo "== $$l"
	  tflint --chdir terraform/$$l --config "$(CURDIR)/.tflint.hcl"
	done

# python3 no Linux e no macOS; no Windows, costuma ser só python
PYTHON := $(shell python3 -c '' 2>/dev/null && echo python3 || echo python)

render: ## Renderiza o que o Argo CD aplicaria, a partir das Applications (saída em .render/)
	$(PYTHON) scripts/renderiza-apps.py

scan: ## Trivy no código próprio (Terraform e manifests)
	trivy config --exit-code 1 --severity MEDIUM,HIGH,CRITICAL --skip-version-check --ignorefile .trivyignore.yaml \
	  --skip-dirs "**/.helm" --skip-dirs "**/.terraform" --skip-dirs .render .

# --- Segredos -----------------------------------------------------------------------------------

seal-cert: ## Exporta o certificado público do Sealed Secrets para o kubeseal (fora do Git)
	cd terraform/bootstrap && $(TF_INIT) >/dev/null && terraform output -raw sealed_secrets_cert_pem > ../../sealed-secrets.pem
	@echo "Use: kubeseal --cert sealed-secrets.pem --format yaml < segredo.yaml > sealed.yaml"

# Senha do banco do Pretix: gerada aqui, cifrada e descartada. Ela não é impressa nem gravada em
# disco. Sai em duas cópias seladas: databases (o CNPG cria o usuário com ela) e applications (o
# Pretix lê). Não sobrescreve: trocar a senha de um banco já criado é outro procedimento.
SENHA_DB_DIR := gitops/aplicacao/pretix/templates
seal-db: seal-cert ## Gera a senha do banco do Pretix e cria os 2 SealedSecrets
	for ns in databases applications; do
	  test ! -e $(SENHA_DB_DIR)/senha-db-$$ns.yaml || { echo "$(SENHA_DB_DIR)/senha-db-$$ns.yaml já existe"; exit 1; }
	done
	senha="$$(openssl rand -hex 24)"
	for ns in databases applications; do
	  kubectl create secret generic pretix-db-credenciais -n $$ns --type kubernetes.io/basic-auth \
	    --from-literal=username=pretix --from-literal=password="$$senha" --dry-run=client -o yaml \
	  | kubeseal --cert sealed-secrets.pem --format yaml > $(SENHA_DB_DIR)/senha-db-$$ns.yaml
	done
	echo "Criados: $(SENHA_DB_DIR)/senha-db-databases.yaml e senha-db-applications.yaml (pode commitar)"

OBS_DIR := gitops/observabilidade/alertas-e-paineis/templates

# Senha do admin do Grafana: gerada aqui e selada, como a do banco. Para ler depois de aplicado:
#   kubectl -n observability get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d
seal-grafana: seal-cert ## Gera a senha do admin do Grafana e cria o SealedSecret
	test ! -e $(OBS_DIR)/senha-grafana.yaml || { echo "$(OBS_DIR)/senha-grafana.yaml já existe"; exit 1; }
	senha="$$(openssl rand -hex 16)"
	kubectl create secret generic grafana-admin -n observability \
	  --from-literal=admin-user=admin --from-literal=admin-password="$$senha" --dry-run=client -o yaml \
	| kubeseal --cert sealed-secrets.pem --format yaml > $(OBS_DIR)/senha-grafana.yaml
	echo "Criado: $(OBS_DIR)/senha-grafana.yaml (pode commitar)"

# Segredos do Alertmanager, digitados por você sem aparecer na tela (read -s): token do bot e
# chat_id do Telegram, e a URL de ping do healthchecks.io. Saem cifrados; nada vai para o disco.
seal-alertas: seal-cert ## Pede token e chat_id do Telegram e a URL do healthchecks.io, e cria o SealedSecret
	test ! -e $(OBS_DIR)/segredos-alertmanager.yaml || { echo "$(OBS_DIR)/segredos-alertmanager.yaml já existe"; exit 1; }
	read -rsp "Token do bot do Telegram: " token; echo
	read -rsp "chat_id do canal do Telegram (-100...): " chat; echo
	read -rsp "URL de ping do healthchecks.io (https://hc-ping.com/...): " url; echo
	test -n "$$token" && test -n "$$chat" && test -n "$$url" || { echo "Os três valores são obrigatórios"; exit 1; }
	kubectl create secret generic alertmanager-segredos -n observability \
	  --from-literal=telegram-token="$$token" --from-literal=telegram-chat-id="$$chat" \
	  --from-literal=watchdog-url="$$url" --dry-run=client -o yaml \
	| kubeseal --cert sealed-secrets.pem --format yaml > $(OBS_DIR)/segredos-alertmanager.yaml
	echo "Criado: $(OBS_DIR)/segredos-alertmanager.yaml (pode commitar)"

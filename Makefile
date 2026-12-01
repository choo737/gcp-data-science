ENV ?= dev
STAGE ?= enterprise
DOMAIN_NAME ?=
TFSTATE_BUCKET ?=
TF_STATE_BUCKET ?=
VAR_FILE ?=

EFFECTIVE_STATE_BUCKET := $(if $(strip $(TFSTATE_BUCKET)),$(strip $(TFSTATE_BUCKET)),$(strip $(TF_STATE_BUCKET)))

ROOTS := \
	stages/sandbox \
	stages/enterprise

NORMALIZED_STAGE := $(patsubst stages/%,%,$(STAGE))
STAGE_DIR := stages/$(NORMALIZED_STAGE)
BACKEND_PREFIX := $(if $(strip $(DOMAIN_NAME)),data-science/$(strip $(DOMAIN_NAME))/$(NORMALIZED_STAGE)/$(ENV),data-science/$(NORMALIZED_STAGE)/$(ENV))

export ENV TFSTATE_BUCKET TF_STATE_BUCKET STAGE DOMAIN_NAME VAR_FILE

.PHONY: help fmt fmt-check validate check-var-file init plan apply destroy test clean

help:
	@echo "Targets: make help | make fmt-check | make validate | make test | make plan | make apply | make destroy | make clean"

fmt:
	terraform fmt -recursive

fmt-check:
	terraform fmt -check -recursive

validate:
	@for dir in $(ROOTS); do \
		echo "==> Validating $$dir"; \
		terraform -chdir="$$dir" init -backend=false -input=false >/dev/null; \
		terraform -chdir="$$dir" validate; \
	done

check-var-file:
	@case "$(STAGE_DIR)" in \
		stages/sandbox|stages/enterprise) ;; \
		*) echo "Invalid STAGE: $(STAGE)" >&2; exit 1 ;; \
	esac; \
	case "$(ENV)" in \
		dev|uat|prod) ;; \
		*) echo "Invalid ENV: $(ENV)" >&2; exit 1 ;; \
	esac; \
	if [ -n "$(strip $(VAR_FILE))" ]; then \
		if [ ! -f "$(strip $(VAR_FILE))" ] && [ ! -f "$(STAGE_DIR)/$(strip $(VAR_FILE))" ]; then \
			echo "ERROR: Missing $(strip $(VAR_FILE)). Run: cp $(strip $(VAR_FILE)).example $(strip $(VAR_FILE))" >&2; \
			exit 1; \
		fi; \
	elif [ "$(NORMALIZED_STAGE)" = "enterprise" ]; then \
		vf="$(STAGE_DIR)/envs/$(ENV).tfvars"; \
		if [ ! -f "$$vf" ]; then \
			echo "ERROR: Missing $$vf. Run: cp $$vf.example $$vf" >&2; \
			exit 1; \
		fi; \
	fi

init:
	@case "$(STAGE_DIR)" in \
		stages/sandbox|stages/enterprise) ;; \
		*) echo "Invalid STAGE: $(STAGE)" >&2; exit 1 ;; \
	esac; \
	case "$(ENV)" in \
		dev|uat|prod) ;; \
		*) echo "Invalid ENV: $(ENV)" >&2; exit 1 ;; \
	esac; \
	if [ -n "$(strip $(DOMAIN_NAME))" ] && ! printf '%s' "$(strip $(DOMAIN_NAME))" | grep -Eq '^[a-z][a-z0-9-]{0,19}[a-z0-9]$$'; then \
		echo "Invalid DOMAIN_NAME: $(DOMAIN_NAME)" >&2; \
		exit 1; \
	fi; \
	if [ -z "$(EFFECTIVE_STATE_BUCKET)" ]; then \
		echo "Set TFSTATE_BUCKET or TF_STATE_BUCKET=<gcs-bucket> before running make init" >&2; \
		exit 1; \
	fi; \
	terraform -chdir="$(STAGE_DIR)" init -reconfigure -input=false \
		-backend-config="bucket=$(EFFECTIVE_STATE_BUCKET)" \
		-backend-config="prefix=$(BACKEND_PREFIX)"

define run_tf_stage
	@$(MAKE) --no-print-directory check-var-file
	@$(MAKE) --no-print-directory init
	@extra=""; \
	if [ "$(NORMALIZED_STAGE)" = "enterprise" ] && [ -f "$(STAGE_DIR)/images.tfvars.json" ]; then \
		extra="-var-file=images.tfvars.json"; \
	fi; \
	if [ -n "$(strip $(VAR_FILE))" ]; then \
		if [ -f "$(STAGE_DIR)/$(strip $(VAR_FILE))" ]; then \
			vf="$(strip $(VAR_FILE))"; \
		else \
			vf="$$(cd "$$(dirname "$(strip $(VAR_FILE))")" && pwd)/$$(basename "$(strip $(VAR_FILE))")"; \
		fi; \
		terraform -chdir="$(STAGE_DIR)" $(1) -input=false -var-file="$$vf" $$extra; \
	elif [ "$(NORMALIZED_STAGE)" = "enterprise" ]; then \
		terraform -chdir="$(STAGE_DIR)" $(1) -input=false -var-file="envs/$(ENV).tfvars" $$extra; \
	elif [ -f "$(STAGE_DIR)/terraform.tfvars" ]; then \
		terraform -chdir="$(STAGE_DIR)" $(1) -input=false -var-file="terraform.tfvars"; \
	else \
		terraform -chdir="$(STAGE_DIR)" $(1) -input=false; \
	fi
endef

plan:
	$(call run_tf_stage,plan)

apply:
	$(call run_tf_stage,apply)

destroy:
	$(call run_tf_stage,destroy)

test:
	python3 -m unittest discover -s tests -v

clean:
	find . \( -name ".terraform" -o -name "__pycache__" -o -name ".pytest_cache" \) -type d -prune -exec rm -rf {} +
	find . \( -name "00_linked.auto.tfvars.json" -o -name "linked.auto.tfvars.json" \) -type f -delete

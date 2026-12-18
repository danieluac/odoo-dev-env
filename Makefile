# ═════════════════════════════════════════════════════════════════════
# Odoo · Ambiente Docker — interface única: make
#
# Quem não sabe Docker só precisa disto:
#
#     make up                              # sobe o ambiente (Odoo + Postgres)
#     make backup                          # backup da BD activa (com filestore)
#     make restore FILE=backups/prod.zip   # restaura um backup (fica a BD activa)
#     make help                            # todos os comandos
#
# TODA a configuração (versão do Odoo, porta, credenciais…) vem do .env —
# criado automaticamente a partir do .env.example na 1ª execução e nunca
# sobrescrito. A versão do Odoo é perguntada no 1º `make up` (ou dada com
# `make up ODOO_VERSION=18.0`) e fica gravada no .env; para mudar, edita
# ODOO_VERSION lá e corre `make up` (cada versão tem containers/volumes/BDs
# isolados). O mesmo código serve todas as versões suportadas.
# ═════════════════════════════════════════════════════════════════════

SHELL := /bin/bash
# -e: cada receita falha à primeira falha — usar `|| true` onde a falha é aceitável
.SHELLFLAGS := -ec
.ONESHELL:
.DEFAULT_GOAL := help

ROOT_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
ENV_FILE := $(ROOT_DIR)/.env
comma := ,

# env(KEY) — lê uma variável do .env (a ÚNICA fonte de configuração).
# Recursivo (avaliado só quando usado, já depois do `init` criar o .env).
env = $(strip $(shell [ -f $(ENV_FILE) ] && sed -nE 's/^[[:space:]]*$(1)[[:space:]]*=[[:space:]]*//p' $(ENV_FILE) | tail -1))

# ── Configuração (tudo vem do .env) ──────────────────────────────────
# Versões do Odoo que este setup suporta (imagens base publicadas, defaults
# do PostgreSQL, flags de demo…). A versão em uso é escolhida uma vez, no
# primeiro `make up` (ver `init`), e gravada em ODOO_VERSION no .env.
SUPPORTED_VERSIONS := 16.0 17.0 18.0 19.0 20.0
# _V: override INTERNO da versão (usado pelo make migrate para operar noutro
# projecto compose sem tocar no .env) — não é para uso na linha de comando.
_V              ?=
ODOO_VERSION     = $(or $(_V),$(call env,ODOO_VERSION))
ODOO_MAJOR       = $(firstword $(subst ., ,$(ODOO_VERSION)))
# ODOO_VERSION=<v> na linha de comando só serve para o 1º arranque (o init
# grava-a no .env); depois disso a versão vem sempre do .env.
CLI_VERSION     := $(if $(filter command line,$(origin ODOO_VERSION)),$(ODOO_VERSION),)
# PostgreSQL por omissão = mínimo exigido pela versão do Odoo (16/17 → 15,
# 18 → 16, 19/20 → 17). POSTGRES_VERSION no .env, se preenchido, sobrepõe-se.
PG_DEFAULT       = $(if $(filter 16 17,$(ODOO_MAJOR)),15,$(if $(filter 18,$(ODOO_MAJOR)),16,17))
POSTGRES_VERSION = $(or $(call env,POSTGRES_VERSION),$(PG_DEFAULT))
ODOO_PORT        = $(call env,ODOO_PORT)
PGUSER           = $(call env,POSTGRES_USER)
ENTERPRISE_DIR   = $(call env,ENTERPRISE_DIR)

# ── Produção, portas e rede (README §4, §8 e §12) ────────────────────
# ENVIRONMENT=prod → odoo.conf de produção (workers, list_db desligado,
# limites, porta gevent), sem modo dev, depuração nem actualização
# automática, e recusa de passwords de fábrica. Vazio ou "dev" = desenvolvimento.
ENVIRONMENT  = $(or $(call env,ENVIRONMENT),dev)
PROD         = $(filter prod,$(ENVIRONMENT))
# IP onde as portas ficam publicadas na máquina: 127.0.0.1 = só a própria
# máquina; 0.0.0.0 = toda a rede (o comportamento antigo, se a variável faltar)
BIND_ADDRESS = $(or $(call env,BIND_ADDRESS),0.0.0.0)
# rede Docker partilhada com outros ambientes/containers (criada se não existir)
DOCKER_NETWORK = $(call env,DOCKER_NETWORK)
# Postgres: vazio = o deste ambiente (serviço db); preenchido = o de outro
# sítio (outro ambiente na rede partilhada, outra máquina, ou o próprio host)
DB_EXTERNAL  = $(call env,DB_HOST)
DB_PORT      = $(or $(call env,DB_PORT),5432)
# produção: workers (vazio = 2 × CPUs + 1, a regra da Odoo) e porta do websocket
ODOO_WORKERS     = $(or $(call env,ODOO_WORKERS),$(shell n=$$(getconf _NPROCESSORS_ONLN 2>/dev/null || nproc 2>/dev/null || echo 1); echo $$((n * 2 + 1))))
ODOO_GEVENT_PORT = $(or $(call env,ODOO_GEVENT_PORT),8072)
# proxy_mode: confiar nos cabeçalhos X-Forwarded-* de um proxy/túnel HTTPS.
# Ligado por omissão (ODOO_PROXY_MODE=0 desliga); em produção sempre ligado.
ODOO_PROXY_MODE  = $(if $(PROD),True,$(if $(filter 0,$(call env,ODOO_PROXY_MODE)),False,True))

# ── Imagem base (BASE_IMAGE no .env) ─────────────────────────────────
# A fase "base" do Dockerfile é publicada no GHCR a cada release, uma por
# versão do Odoo. Por omissão o build local parte dela (rápido) e só
# acrescenta as dependências dos repos de módulos. Se não estiver acessível,
# o alvo _base-image devolve "base" = construir tudo localmente a partir da
# imagem oficial. BASE_IMAGE=local força o build local; outro valor = outra
# imagem/registo.
IMAGE_REPO     := ghcr.io/danieluac/odoo-dev-env
BASE_IMAGE_CFG  = $(call env,BASE_IMAGE)
BASE_IMAGE      = $(if $(BASE_IMAGE_CFG),$(BASE_IMAGE_CFG),$(IMAGE_REPO):$(ODOO_VERSION))

# ── Dados de demonstração (ODOO_DEMO no .env; só afecta BDs novas e instalações) ──
# Até à 18 o Odoo carrega demo por omissão (--without-demo=all desliga);
# a partir da 19 não carrega (--with-demo liga). A flag certa para a versão:
ODOO_DEMO   = $(call env,ODOO_DEMO)

# ── Actualização automática de módulos (AUTO_UPDATE no .env) ─────────
# Lista de módulos (a,b,c) cujas pastas são observadas dentro do container;
# a cada alteração corre `odoo -u` sobre a BD activa (scripts/watch_update.py).
AUTO_UPDATE = $(call env,AUTO_UPDATE)
WATCH_PID   = /var/lib/odoo/.watch_update.pid
_DEMO_NEWCLI = $(filter 19 2% 3%,$(ODOO_MAJOR))
DEMO_FLAG   = $(if $(filter 1,$(ODOO_DEMO)),$(if $(_DEMO_NEWCLI),--with-demo,),$(if $(_DEMO_NEWCLI),,--without-demo=all))
DEMO_LABEL  = $(if $(filter 1,$(ODOO_DEMO)),com dados de demonstração,sem dados de demonstração)

# ── Edição: Enterprise se o módulo web_enterprise existir em ENTERPRISE_DIR ou
# em qualquer pasta de addons (addons/, repos/, ADDONS_PATHS). Nesse caso as
# BDs novas são criadas já com web_enterprise instalado.
ENTERPRISE_ABS   = $(if $(ENTERPRISE_DIR),$(call addons_abs,$(ENTERPRISE_DIR)),)
ENTERPRISE_FOUND = $(firstword $(wildcard $(foreach d,$(ENTERPRISE_ABS) $(foreach m,$(ADDONS_MAP),$(firstword $(subst =,$(space),$(m)))),$(d)/web_enterprise/__manifest__.py)))
EDITION      = $(if $(ENTERPRISE_FOUND),Enterprise,Community)
INIT_MODULES = base$(if $(ENTERPRISE_FOUND),$(comma)web_enterprise,)
BACKUP_RAW       = $(call env,BACKUP_DIR)
BACKUP_ABS       = $(if $(filter /%,$(BACKUP_RAW)),$(BACKUP_RAW),$(abspath $(ROOT_DIR)/$(if $(BACKUP_RAW),$(BACKUP_RAW),backups)))

# ── Módulos de outros repositórios (sem tocar em ficheiros versionados) ──
# Duas formas, que podem coexistir:
#
#  1. repos/ — pasta IGNORADA pelo git dentro do setup. Clona lá os repos de
#     módulos (qualquer estrutura interna). Toda a pasta é montada em
#     /mnt/repos e cada pasta que contenha módulos (uma pasta com
#     __manifest__.py lá dentro) é descoberta automaticamente e entra no
#     addons_path. Não precisa de configuração nenhuma.
#
#  2. ADDONS_PATHS no .env — lista separada por vírgula de pastas de addons
#     FORA do setup (absolutas, ~/… ou relativas à raiz do repo). Cada uma é
#     montada em /mnt/addons/<nome> por um override de compose gerado.
#
# Ordem no addons_path: enterprise, addons/, repos/ (alfabética), ADDONS_PATHS
# (pela ordem do .env).
empty :=
space := $(empty) $(empty)
REPOS_DIR := $(ROOT_DIR)/repos
# pastas de addons dentro de repos/: pais das pastas de módulo (host, absolutas)
# (ignora .git, node_modules e a pasta setup/ dos repos OCA, que só tem symlinks)
REPOS_ADDONS := $(sort $(shell [ -d $(REPOS_DIR) ] && find $(REPOS_DIR) -maxdepth 8 -name __manifest__.py -not -path '*/.git/*' -not -path '*/node_modules/*' -not -path '$(REPOS_DIR)/*/setup/*' 2>/dev/null | sed -E 's#/[^/]+/__manifest__\.py$$##' | sort -u))
repos_mnt = $(patsubst $(REPOS_DIR)%,/mnt/repos%,$(1))

ADDONS_PATHS = $(strip $(subst $(comma),$(space),$(call env,ADDONS_PATHS)))
# caminho absoluto no host (aceita ~/, absoluto ou relativo à raiz do repo)
addons_abs  = $(abspath $(if $(filter /%,$(1)),$(1),$(if $(filter ~/%,$(1)),$(HOME)/$(patsubst ~/%,%,$(1)),$(ROOT_DIR)/$(1))))
_bn = $(notdir $(call addons_abs,$(1)))
_pn = $(notdir $(patsubst %/,%,$(dir $(call addons_abs,$(1)))))
_ALL_BN = $(foreach p,$(ADDONS_PATHS),$(call _bn,$(p)))
# nome do mount: o nome da pasta; se duas pastas tiverem o mesmo nome
# (ex.: a/addons e b/addons), usa <pai>-<pasta> para as distinguir
addons_name = $(if $(filter-out 1,$(words $(filter $(call _bn,$(1)),$(_ALL_BN)))),$(call _pn,$(1))-$(call _bn,$(1)),$(call _bn,$(1)))
addons_mnt  = /mnt/addons/$(call addons_name,$(1))
ADDONS_NAMES = $(foreach p,$(ADDONS_PATHS),$(call addons_name,$(p)))
ADDONS_COMPOSE = $(ROOT_DIR)/config/docker-compose.addons.yml
# requirements.txt dos repos de módulos → agregados em config/requirements.addons.txt,
# que o Dockerfile instala no build (make up reconstrói a imagem quando mudam).
# Em repos/ e addons/: todos os requirements.txt. Em cada pasta de ADDONS_PATHS:
# o da própria pasta e os das pastas-mãe até à raiz do repo git (é aí que
# normalmente está).
ADDONS_REQ = $(ROOT_DIR)/config/requirements.addons.txt
REPOS_REQ := $(sort $(shell find $(ROOT_DIR)/addons $(REPOS_DIR) -maxdepth 8 -name requirements.txt -not -path '*/.git/*' -not -path '*/node_modules/*' -not -path '*/venv/*' -not -path '*/.venv/*' -not -path '$(REPOS_DIR)/*/setup/*' 2>/dev/null))
# Pacotes que NÃO existem no PyPI — só como pacotes do sistema Ubuntu/Debian.
# Aparecem em requirements.txt feitos com `pip freeze` no Python do sistema e
# fariam o build falhar. São retirados da agregação (ficam como comentário
# "# ignorado:"). Acrescenta outros em ADDONS_REQUIREMENTS_IGNORE no .env.
REQ_IGNORE_BUILTIN := apturl command-not-found python-apt ubuntu-drivers-common \
  ubuntu-pro-client ubuntu-advantage-tools unattended-upgrades language-selector \
  screen-resolution-extra xkit usb-creator cupshelpers defer louis brlapi \
  systemd-python ufw distro-info apt-xapian-index reportbug python-xapian \
  nvidia-ml-py3 blinker-compat
REQ_IGNORE = $(REQ_IGNORE_BUILTIN) $(subst $(comma),$(space),$(call env,ADDONS_REQUIREMENTS_IGNORE))

# pares host=container de TODAS as pastas de addons (addons/ do repo primeiro)
ADDONS_MAP = $(ROOT_DIR)/addons=/mnt/extra-addons \
  $(foreach p,$(REPOS_ADDONS),$(p)=$(call repos_mnt,$(p))) \
  $(foreach p,$(ADDONS_PATHS),$(call addons_abs,$(p))=$(call addons_mnt,$(p)))
# addons_path (lado container) pela ordem de prioridade do Odoo
ADDONS_PATH_CE = $(subst $(space),,$(foreach m,$(ADDONS_MAP),$(comma)$(lastword $(subst =,$(space),$(m)))))
ADDONS_PATH    = $(if $(ENTERPRISE_DIR),/mnt/enterprise$(ADDONS_PATH_CE),$(patsubst $(comma)%,%,$(ADDONS_PATH_CE)))
# pathMappings do VS Code: repos/ inteira num só mapeamento
LAUNCH_MAP = $(ROOT_DIR)/addons=/mnt/extra-addons $(REPOS_DIR)=/mnt/repos \
  $(foreach p,$(ADDONS_PATHS),$(call addons_abs,$(p))=$(call addons_mnt,$(p)))

# ── Parâmetros por comando (argumentos, não configuração) ────────────
FILE       ?=
MODULE     ?=
# scaffold: pasta de addons de destino (default: addons/ do repo);
# lib-add/lib-rm/lib-ls: pasta cujo requirements.txt se gere (alternativa a MODULE)
IN         ?=
# lib-add/lib-rm: biblioteca(s) Python, separadas por vírgula (ex.: requests,pkg==1.2)
PKG        ?=
FILESTORE  ?= 1
# restore: neutralizar crons/email (1) ou não (0); por omissão 1 em dev, 0 em
# produção (repor um backup de produção em produção não pode desligar nada)
NEUTRALIZE ?=
NEUTRALIZE_EFF = $(or $(NEUTRALIZE),$(if $(PROD),0,1))
# migração: TO=<versão destino>, FROM=<versão origem> (default: a do .env)
TO         ?=
FROM       ?=
SWITCH     ?= 0
MODE       ?= test
# internos (usados pelo make migrate nas chamadas recursivas)
RESTORE_START ?= 1
BACKUP_NAME   ?=
OPENUPGRADE_REPO ?= https://github.com/OCA/OpenUpgrade.git
MIGRATIONS_DIR   := $(ROOT_DIR)/migrations
DB_FROM_CLI := $(if $(filter command line,$(origin DB)),1,)
# BD alvo: DB=<nome> na CLI > derivada do FILE (restore) > ODOO_DB do .env
ifneq ($(origin DB),command line)
DB = $(or $(if $(FILE),$(basename $(notdir $(FILE)))),$(call env,ODOO_DB))
endif

# ── docker compose: um projecto por versão (e por INSTANCE) → ambientes isolados ──
# odoo-<versão>[-<INSTANCE>]: sem INSTANCE, dois clones deste repo com a mesma
# versão partilhariam o projecto e o `make up` de um recriava os containers do outro.
INSTANCE = $(call env,INSTANCE)
PROJECT  = odoo-$(subst .,-,$(ODOO_VERSION))$(if $(INSTANCE),-$(INSTANCE),)
# imagem final (base + bibliotecas dos repos de módulos deste clone) também
# por projecto: dois clones da mesma versão com requirements.txt diferentes
# não podem partilhar a etiqueta, senão o restart/install/debug de um usava
# a imagem construída pelo outro.
ODOO_IMAGE = odoo-custom:$(ODOO_VERSION)$(if $(INSTANCE),-$(INSTANCE),)
# nomes únicos na rede (o do projecto + -db): o Odoo liga-se ao Postgres por
# DB_ALIAS e não por "db", que numa rede partilhada podia ser o de outro ambiente
DB_ALIAS    = $(PROJECT)-db
ODOO_ALIAS  = $(PROJECT)
DB_HOST_EFF = $(or $(DB_EXTERNAL),$(DB_ALIAS))
DB_PORT_EFF = $(if $(DB_EXTERNAL),$(DB_PORT),5432)
COMPOSE_FILES = -f $(ROOT_DIR)/docker-compose.yml \
  $(if $(DB_EXTERNAL),,-f $(ROOT_DIR)/docker-compose.db.yml) \
  $(if $(DB_EXTERNAL),,$(if $(filter 1,$(call env,PG_TUNING)),-f $(ROOT_DIR)/docker-compose.pg-tuning.yml,)) \
  $(if $(ENTERPRISE_DIR),-f $(ROOT_DIR)/docker-compose.enterprise.yml,) \
  $(if $(DB_EXTERNAL),,$(if $(call env,POSTGRES_PORT),-f $(ROOT_DIR)/docker-compose.db-port.yml,)) \
  $(if $(DOCKER_NETWORK),-f $(ROOT_DIR)/docker-compose.network.yml $(if $(DB_EXTERNAL),,-f $(ROOT_DIR)/docker-compose.db-network.yml),) \
  $(if $(PROD),-f $(ROOT_DIR)/docker-compose.prod.yml,) \
  $(if $(ADDONS_PATHS),-f $(ADDONS_COMPOSE),)
# Variáveis calculadas passadas no ambiente: o compose lê o .env, mas uma
# variável de ambiente tem precedência — assim o override interno _V, o
# PostgreSQL derivado da versão, a etiqueta da imagem, os nomes na rede e os
# valores por omissão chegam ao compose. Em produção o modo dev fica desligado.
COMPOSE_ENV = ODOO_VERSION=$(ODOO_VERSION) POSTGRES_VERSION=$(POSTGRES_VERSION) ODOO_IMAGE=$(ODOO_IMAGE) \
  BIND_ADDRESS=$(BIND_ADDRESS) DB_HOST_EFF=$(DB_HOST_EFF) DB_PORT_EFF=$(DB_PORT_EFF) \
  DB_ALIAS=$(DB_ALIAS) ODOO_ALIAS=$(ODOO_ALIAS) ODOO_GEVENT_PORT=$(ODOO_GEVENT_PORT) \
  $(if $(PROD),ODOO_DEV=none,)
COMPOSE  = $(COMPOSE_ENV) docker compose --project-directory $(ROOT_DIR) -p $(PROJECT) $(COMPOSE_FILES)
# Acesso ao Postgres: exec no container db deste ambiente ou, com DB_HOST, um
# container descartável com o cliente da mesma versão (POSTGRES_VERSION), na
# rede partilhada. A password segue por variável de ambiente, fora do argv.
DB_CLIENT   = PGPASSWORD='$(call env,POSTGRES_PASSWORD)' docker run --rm $(1) \
  $(if $(DOCKER_NETWORK),--network $(DOCKER_NETWORK),) --add-host host.docker.internal:host-gateway \
  -e PGHOST=$(DB_EXTERNAL) -e PGPORT=$(DB_PORT) -e PGPASSWORD pgvector/pgvector:pg$(POSTGRES_VERSION)
EXEC_DB     = $(if $(DB_EXTERNAL),$(call DB_CLIENT,-i),$(COMPOSE) exec -T db)
EXEC_DB_TTY = $(if $(DB_EXTERNAL),$(call DB_CLIENT,-it),$(COMPOSE) exec db)
PSQL        = $(EXEC_DB) psql -U $(PGUSER)
# Garantir o Postgres disponível antes de mexer na BD: arrancar o deste
# ambiente, ou esperar (até 30 s) pelo de outro sítio.
DB_START_LOCAL = $(COMPOSE) up -d --wait db
DB_START_EXT   = $(EXEC_DB) sh -c 'for i in $$(seq 30); do pg_isready -q -U $(PGUSER) && exit 0; sleep 1; done; exit 1' \
  || { printf "$(C_RED)✗ o Postgres em $(DB_EXTERNAL):$(DB_PORT) não responde$(C_RESET) $(C_DIM)(DB_HOST/DB_PORT/DOCKER_NETWORK no .env; o ambiente que o serve tem de estar a correr)$(C_RESET)\n"; exit 1; }
DB_START       = $(if $(DB_EXTERNAL),$(DB_START_EXT),$(DB_START_LOCAL))
DB_START_QUIET = $(if $(DB_EXTERNAL),$(DB_START_EXT),$(DB_START_LOCAL) >/dev/null 2>&1 || $(DB_START_LOCAL))
# one-off: container descartável do serviço odoo (não mexe no servidor)
RUN_ODOO = $(COMPOSE) run --rm -T --no-deps odoo

# ── Cores ────────────────────────────────────────────────────────────
C_CYAN  := \033[0;36m
C_GREEN := \033[0;32m
C_YELL  := \033[0;33m
C_RED   := \033[0;31m
C_BOLD  := \033[1m
C_DIM   := \033[2m
C_RESET := \033[0m

# ═════════════════════════════════════════════════════════════════════
# Help
# ═════════════════════════════════════════════════════════════════════
.PHONY: help
help:  ## Mostra esta ajuda
	@printf "$(C_BOLD)Odoo · ambiente Docker$(C_RESET)  $(C_DIM)(versão: $(if $(ODOO_VERSION),$(ODOO_VERSION),— corre make up) · BD activa: $(if $(DB),$(DB),—))$(C_RESET)\n\n"
	@awk 'BEGIN {FS = ":.*?## "} /^[a-zA-Z_.%-]+:.*?## / { \
		printf "  $(C_CYAN)%-14s$(C_RESET) %s\n", $$1, $$2 \
	}' $(MAKEFILE_LIST)
	@printf "\n$(C_DIM)Parâmetros:$(C_RESET) DB=<nome>  FILE=<backup>  MODULE=<a,b,c>  FILESTORE=0  NEUTRALIZE=0\n"
	@printf "$(C_DIM)Exemplos:$(C_RESET)\n"
	@printf "  make up                                # sobe tudo (1ª vez pergunta a versão do Odoo, cria o .env e demora mais)\n"
	@printf "  make up ODOO_VERSION=18.0              # 1ª vez sem perguntar (versões: $(SUPPORTED_VERSIONS))\n"
	@printf "  make backup                            # backup da BD activa com filestore → backups/\n"
	@printf "  make backup DB=outra FILESTORE=0       # backup doutra BD, sem filestore\n"
	@printf "  make restore FILE=backups/prod.zip     # restaura; a BD 'prod' fica activa\n"
	@printf "  make scaffold MODULE=minha_app         # cria a estrutura de um módulo novo em addons/ (IN=<pasta> noutra)\n"
	@printf "  make migrate DB=prod TO=17.0           # migra a BD 'prod' da versão actual para a 17.0 (OpenUpgrade)\n"
	@printf "  make migrate-module MODULE=x TO=18.0   # migra o código do módulo x para a 18.0 (semi-automático)\n"
	@printf "  make debug                             # sobe com debugpy em :5678 (attach do VS Code ou PyCharm)\n"
	@printf "  make pycharm                           # valores para a configuração \"Attach to DAP\" do PyCharm\n"
	@printf "  make watch MODULE=minha_app            # actualiza o módulo a cada alteração (permanente: AUTO_UPDATE no .env)\n"
	@printf "  make lib-add PKG=requests MODULE=x     # biblioteca Python no requirements.txt do módulo x, já instalada (lib-rm, lib-ls)\n"
	@printf "\n$(C_DIM)Configuração (versão do Odoo, porta, credenciais, pastas de addons…): edita o .env e corre make up$(C_RESET)\n"
	@printf "$(C_DIM)Produção: ENVIRONMENT=prod no .env · portas só nesta máquina: BIND_ADDRESS=127.0.0.1 · Postgres partilhado: DOCKER_NETWORK + DB_HOST$(C_RESET)\n"
	@printf "$(C_DIM)Opções do odoo.conf fixadas à mão: config/odoo.local.conf (nunca é sobrescrito)$(C_RESET)\n"

# ═════════════════════════════════════════════════════════════════════
# Pré-requisitos e ficheiros gerados
# ═════════════════════════════════════════════════════════════════════
.PHONY: guard
guard:
	@command -v docker >/dev/null 2>&1 || { printf "$(C_RED)✗ Docker não está instalado$(C_RESET) — instala em https://docs.docker.com/get-docker/\n"; exit 1; }
	docker info >/dev/null 2>&1 || { printf "$(C_RED)✗ o Docker não está a correr$(C_RESET) — abre o Docker Desktop (ou: sudo systemctl start docker)\n"; exit 1; }
	docker compose version >/dev/null 2>&1 || { printf "$(C_RED)✗ falta o Docker Compose v2$(C_RESET) — vem incluído no Docker Desktop / plugin docker-compose-v2\n"; exit 1; }
	# rede partilhada (DOCKER_NETWORK): o compose exige que exista — cria-a na 1ª vez
	net="$(DOCKER_NETWORK)"
	if [ -n "$$net" ] && ! docker network inspect "$$net" >/dev/null 2>&1; then
		echo "$$net" | grep -qE '^[A-Za-z0-9][A-Za-z0-9_.-]*$$' || { printf "$(C_RED)✗ DOCKER_NETWORK inválido no .env ('$$net'): letras, dígitos, _ . e -$(C_RESET)\n"; exit 1; }
		docker network create "$$net" >/dev/null
		printf "$(C_GREEN)✓ rede Docker $$net criada$(C_RESET) $(C_DIM)(partilhada: outros ambientes com o mesmo DOCKER_NETWORK ligam-se a ela)$(C_RESET)\n"
	fi

.PHONY: init
init:  ## Cria o .env (a partir do .env.example) e as pastas — idempotente
	@if [ ! -f $(ENV_FILE) ]; then
		cp $(ROOT_DIR)/.env.example $(ENV_FILE)
		printf "$(C_GREEN)✓ .env criado a partir do .env.example$(C_RESET) $(C_DIM)(edita-o para mudar versão/porta/credenciais — nunca é sobrescrito)$(C_RESET)\n"
	fi
	# versão do Odoo: escolhida uma vez (pergunta, ou ODOO_VERSION=<v> na linha
	# de comando) e gravada no .env; a partir daí vem sempre de lá
	cur="$(call env,ODOO_VERSION)"
	if [ -n "$(CLI_VERSION)" ] && [ -n "$$cur" ] && [ "$$cur" != "$(CLI_VERSION)" ]; then
		printf "$(C_RED)✗ este ambiente é o do Odoo $$cur$(C_RESET) $(C_DIM)— para mudar de versão edita ODOO_VERSION no .env e corre make up (cada versão fica num ambiente isolado)$(C_RESET)\n"
		exit 1
	fi
	if [ -z "$$cur" ]; then
		v="$(CLI_VERSION)"
		if [ -z "$$v" ]; then
			if [ -t 0 ]; then
				printf "$(C_BOLD)Que versão do Odoo queres neste ambiente?$(C_RESET) $(C_DIM)(fica gravada em ODOO_VERSION no .env)$(C_RESET)\n"
				printf "  versões suportadas: $(C_CYAN)$(SUPPORTED_VERSIONS)$(C_RESET)\n"
				read -r -p "Versão do Odoo: " v
			else
				printf "$(C_RED)✗ versão do Odoo não definida$(C_RESET) — corre: make up ODOO_VERSION=<versão> $(C_DIM)(suportadas: $(SUPPORTED_VERSIONS))$(C_RESET) ou preenche ODOO_VERSION no .env\n"
				exit 1
			fi
		fi
		case "$$v" in [0-9]|[0-9][0-9]) v="$$v.0";; esac
		echo " $(SUPPORTED_VERSIONS) " | grep -q " $$v " || { printf "$(C_RED)✗ versão '$$v' não suportada$(C_RESET) — usa uma de: $(SUPPORTED_VERSIONS)\n"; exit 1; }
		$(MAKE) --no-print-directory _set-env KEY=ODOO_VERSION VAL="$$v"
	fi
	mkdir -p $(ROOT_DIR)/addons $(ROOT_DIR)/config $(ROOT_DIR)/backups $(ROOT_DIR)/repos
	# as opções do odoo.conf que o utilizador fixa à mão: criado uma vez, com
	# exemplos comentados, e nunca mais tocado pelo make
	if [ ! -f $(ODOO_LOCAL_CONF) ]; then
		echo "$$ODOO_LOCAL_CONF_TEMPLATE" > $(ODOO_LOCAL_CONF)
	fi
	# override de compose com as pastas ADDONS_PATHS (gerado aqui, no init, para
	# que TODOS os comandos — down, status, logs… — vejam os mesmos mounts)
	if [ -n "$(ADDONS_PATHS)" ]; then
		echo "$$ADDONS_COMPOSE_CONTENT" > $(ADDONS_COMPOSE)
	else
		rm -f $(ADDONS_COMPOSE)
	fi
	# dependências python dos repos de módulos → config/requirements.addons.txt
	# (sempre gerado, mesmo vazio: o Dockerfile faz COPY dele)
	req_up() {
		d="$$1"; n=0
		while :; do
			[ -f "$$d/requirements.txt" ] && echo "$$d/requirements.txt"
			n=$$((n+1))
			if [ -e "$$d/.git" ] || [ "$$d" = "/" ] || [ "$$d" = "$$HOME" ] || [ "$$d" = "$(ROOT_DIR)" ] || [ $$n -ge 6 ]; then break; fi
			d="$$(dirname "$$d")"
		done
	}
	{
		echo "# GERADO automaticamente pelo make — NÃO editar."
		echo "# Junta os requirements.txt encontrados nas pastas de módulos (addons/, repos/,"
		echo "# ADDONS_PATHS). Instalado na imagem pelo Dockerfile; make up reconstrói quando muda."
		{ for f in $(REPOS_REQ); do echo "$$f"; done
		  # ADDONS_PATHS: o requirements.txt da pasta e das pastas-mãe (req_up) e os
		  # dos próprios módulos lá dentro (<pasta>/<módulo>/requirements.txt)
		  for p in $(foreach p,$(ADDONS_PATHS),$(call addons_abs,$(p))); do
		  	req_up "$$p"
		  	find "$$p" -mindepth 2 -maxdepth 3 -name requirements.txt -not -path '*/.git/*' -not -path '*/node_modules/*' 2>/dev/null | sort
		  done
		} | awk '!seen[$$0]++' | while read -r f; do
			echo; echo "# --- $$f"
			# nome do pacote normalizado (minúsculas, _→-) comparado com a lista a ignorar
			grep -vE '^[[:space:]]*(#|$$)' "$$f" | awk -v ign=" $$(echo '$(REQ_IGNORE)' | tr 'A-Z_' 'a-z-') " '{
				n=$$0; sub(/^[[:space:]]+/,"",n); sub(/[[:space:]]*([=<>!~;@\[ ].*)?$$/,"",n); gsub(/_/,"-",n); n=tolower(n)
				if (n != "" && index(ign, " " n " ")) print "# ignorado: " $$0; else print
			}' || true
		done
	} > $(ADDONS_REQ).tmp
	# só substitui se mudou (evita invalidar a cache do build sem necessidade)
	if ! cmp -s $(ADDONS_REQ).tmp $(ADDONS_REQ) 2>/dev/null; then mv $(ADDONS_REQ).tmp $(ADDONS_REQ); else rm -f $(ADDONS_REQ).tmp; fi

# valida que as variáveis obrigatórias existem e não estão vazias no .env
.PHONY: check-env
check-env: init
	@missing=0
	# cada pasta de ADDONS_PATHS tem de existir (senão o Docker montava uma
	# pasta vazia e os módulos "desapareciam" sem erro)
	for m in $(ADDONS_MAP); do
		h="$${m%%=*}"
		[ -d "$$h" ] || { printf "$(C_RED)✗ pasta de addons não existe: $$h$(C_RESET) $(C_DIM)(ADDONS_PATHS no .env)$(C_RESET)\n"; missing=1; }
	done
	[ "$(words $(sort $(ADDONS_NAMES)))" = "$(words $(ADDONS_NAMES))" ] || { printf "$(C_RED)✗ ADDONS_PATHS tem pastas com o mesmo nome e a mesma pasta-mãe — renomeia uma$(C_RESET)\n"; missing=1; }
	for v in ODOO_VERSION ODOO_PORT ODOO_DB POSTGRES_USER POSTGRES_PASSWORD ADMIN_PASSWD ODOO_LOG ODOO_DEV ODOO_DEBUG_PORT; do
		if ! grep -qE "^[[:space:]]*$$v[[:space:]]*=[[:space:]]*[^[:space:]]" $(ENV_FILE); then
			printf "$(C_RED)✗ variável $$v em falta ou vazia no .env$(C_RESET)\n"
			missing=1
		fi
	done
	[ $$missing -eq 0 ] || { printf "$(C_DIM)  compara o teu .env com o .env.example$(C_RESET)\n"; exit 1; }
	echo " $(SUPPORTED_VERSIONS) " | grep -q " $(ODOO_VERSION) " || { printf "$(C_RED)✗ ODOO_VERSION=$(ODOO_VERSION) não é suportada$(C_RESET) — usa uma de: $(SUPPORTED_VERSIONS)\n"; exit 1; }
	echo "$(POSTGRES_VERSION)" | grep -qE '^[0-9]+$$' || { printf "$(C_RED)✗ POSTGRES_VERSION inválido no .env ('$(POSTGRES_VERSION)'): só o número major (ex.: 16) ou vazio$(C_RESET)\n"; exit 1; }
	inst="$(call env,INSTANCE)"
	echo "$$inst" | grep -qE '^[a-z0-9_-]*$$' || { printf "$(C_RED)✗ INSTANCE inválido no .env ('$$inst'): usa só minúsculas, dígitos, - e _$(C_RESET)\n"; exit 1; }
	echo "$(ODOO_DEMO)" | grep -qE '^[01]?$$' || { printf "$(C_RED)✗ ODOO_DEMO inválido no .env ('$(ODOO_DEMO)'): usa 0 ou 1$(C_RESET)\n"; exit 1; }
	echo "$(AUTO_UPDATE)" | grep -qE '^([a-z0-9_]+(,[a-z0-9_]+)*)?$$' || { printf "$(C_RED)✗ AUTO_UPDATE inválido no .env ('$(AUTO_UPDATE)'): nomes de módulos separados por vírgula, sem espaços$(C_RESET)\n"; exit 1; }
	# produção, portas e rede
	echo "$(call env,ENVIRONMENT)" | grep -qE '^(dev|prod)?$$' || { printf "$(C_RED)✗ ENVIRONMENT inválido no .env ('$(call env,ENVIRONMENT)'): usa dev ou prod$(C_RESET)\n"; exit 1; }
	echo "$(BIND_ADDRESS)" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$$' || { printf "$(C_RED)✗ BIND_ADDRESS inválido no .env ('$(BIND_ADDRESS)'): um IPv4, ex.: 127.0.0.1 (só esta máquina) ou 0.0.0.0 (toda a rede)$(C_RESET)\n"; exit 1; }
	echo "$(DOCKER_NETWORK)" | grep -qE '^([A-Za-z0-9][A-Za-z0-9_.-]*)?$$' || { printf "$(C_RED)✗ DOCKER_NETWORK inválido no .env ('$(DOCKER_NETWORK)'): letras, dígitos, _ . e -$(C_RESET)\n"; exit 1; }
	echo "$(DB_EXTERNAL)" | grep -qE '^[A-Za-z0-9._-]*$$' || { printf "$(C_RED)✗ DB_HOST inválido no .env ('$(DB_EXTERNAL)'): um nome ou IP, sem espaços$(C_RESET)\n"; exit 1; }
	for p in "DB_PORT=$(DB_PORT)" "ODOO_GEVENT_PORT=$(ODOO_GEVENT_PORT)" "ODOO_WORKERS=$(ODOO_WORKERS)"; do
		echo "$${p#*=}" | grep -qE '^[0-9]+$$' || { printf "$(C_RED)✗ $${p%%=*} inválido no .env ('$${p#*=}'): só números$(C_RESET)\n"; exit 1; }
	done
	echo "$(call env,ODOO_PROXY_MODE)" | grep -qE '^[01]?$$' || { printf "$(C_RED)✗ ODOO_PROXY_MODE inválido no .env: usa 0 ou 1$(C_RESET)\n"; exit 1; }
	if [ -n "$(PROD)" ]; then
		bad=0
		[ "$(call env,ADMIN_PASSWD)" != "admin" ] || { printf "$(C_RED)✗ produção: ADMIN_PASSWD ainda é a de fábrica (admin) — define uma password forte no .env$(C_RESET)\n"; bad=1; }
		[ "$(call env,POSTGRES_PASSWORD)" != "odoo" ] || { printf "$(C_RED)✗ produção: POSTGRES_PASSWORD ainda é a de fábrica (odoo) — define uma password forte no .env$(C_RESET) $(C_DIM)(num Postgres já criado, muda-a também lá: make psql → ALTER USER …)$(C_RESET)\n"; bad=1; }
		[ "$(ODOO_DEMO)" != "1" ] || { printf "$(C_RED)✗ produção: ODOO_DEMO=1 criaria BDs com dados de demonstração — põe ODOO_DEMO=0$(C_RESET)\n"; bad=1; }
		if [ -z "$(DB_EXTERNAL)" ] && [ "$(call env,PG_TUNING)" = "1" ]; then
			printf "$(C_RED)✗ produção: PG_TUNING=1 desliga o fsync do PostgreSQL (perda de dados num crash) — põe PG_TUNING=0$(C_RESET)\n"; bad=1
		fi
		[ "$(ODOO_GEVENT_PORT)" != "$(ODOO_PORT)" ] || { printf "$(C_RED)✗ produção: ODOO_GEVENT_PORT tem de ser diferente de ODOO_PORT$(C_RESET)\n"; bad=1; }
		[ $$bad -eq 0 ] || exit 1
		[ "$(BIND_ADDRESS)" != "0.0.0.0" ] || printf "$(C_YELL)! produção com BIND_ADDRESS=0.0.0.0: o Odoo fica exposto directamente na rede — recomendado 127.0.0.1 atrás de um reverse proxy com HTTPS$(C_RESET)\n"
		[ -z "$(AUTO_UPDATE)" ] || printf "$(C_YELL)! produção: AUTO_UPDATE é ignorado (só existe em desenvolvimento)$(C_RESET)\n"
	fi
	if [ -n "$(ENTERPRISE_DIR)" ] && [ ! -f "$(ENTERPRISE_ABS)/web_enterprise/__manifest__.py" ]; then
		printf "$(C_YELL)! ENTERPRISE_DIR=$(ENTERPRISE_DIR) não contém o módulo web_enterprise — confirma o caminho (e a versão) dos addons Enterprise$(C_RESET)\n"
	fi

# impede que este clone tome conta de um projecto compose já usado por OUTRA
# pasta (mesma versão sem INSTANCE) — o `up` recriaria os containers dela
.PHONY: _check-project
_check-project: guard check-env
	@cid=$$($(COMPOSE) ps -aq 2>/dev/null | head -1)
	if [ -n "$$cid" ]; then
		owner=$$(docker inspect --format '{{ index .Config.Labels "com.docker.compose.project.working_dir" }}' "$$cid" 2>/dev/null || true)
		if [ -n "$$owner" ] && [ "$$owner" != "$(ROOT_DIR)" ]; then
			printf "$(C_RED)✗ o projecto Docker '$(PROJECT)' já pertence a outra pasta:$(C_RESET) $$owner\n"
			printf "$(C_YELL)  continuar iria recriar (matar) os containers desse ambiente.$(C_RESET)\n"
			printf "$(C_YELL)  Para ter os dois a correr: no .env desta pasta define INSTANCE=<nome> e uma ODOO_PORT diferente.$(C_RESET)\n"
			exit 1
		fi
	fi

# ── Templates do make scaffold (placeholders @X@ substituídos na receita) ──
define SCAFFOLD_MANIFEST
{
    'name': '@TITLE@',
    'summary': 'Resumo curto do que o módulo faz',
    'description': """
Descrição longa do módulo @MODULE@.
""",
    'author': '@AUTHOR@',
    'website': '@WEBSITE@',
    'contributors': [@CONTRIB@],
    'category': 'Uncategorized',
    'version': '@VERSION@',
    'license': 'LGPL-3',
    'depends': ['base'],
    'data': [
        'security/ir.model.access.csv',
        'views/views.xml',
    ],
    'application': False,
    'installable': True,
}
endef
export SCAFFOLD_MANIFEST

define SCAFFOLD_MODELS
from odoo import models, fields  # noqa: F401


# Exemplo de modelo — descomenta e adapta:
#
# class @CLASS@(models.Model):
#     _name = '@MODULE@.@MODULE@'
#     _description = '@TITLE@'
#
#     name = fields.Char(string='Nome', required=True)
endef
export SCAFFOLD_MODELS

define SCAFFOLD_VIEWS
<?xml version="1.0" encoding="utf-8"?>
<odoo>
    <!-- Vistas, menus e acções do módulo @MODULE@.
         Exemplo de acção + menu (descomenta e adapta):

    <record id="action_@MODULE@" model="ir.actions.act_window">
        <field name="name">@TITLE@</field>
        <field name="res_model">@MODULE@.@MODULE@</field>
        <field name="view_mode">tree,form</field>
    </record>
    <menuitem id="menu_@MODULE@" name="@TITLE@" action="action_@MODULE@"/>
    -->
</odoo>
endef
export SCAFFOLD_VIEWS

define SCAFFOLD_README
# @TITLE@

Descrição do módulo @MODULE@.

Instalação no ambiente: `make install MODULE=@MODULE@`
endef
export SCAFFOLD_README

# odoo.conf — derivado do .env e regenerado em cada make up / make restart;
# as opções de config/odoo.local.conf sobrepõem-se (scripts/merge_conf.awk)
ODOO_LOCAL_CONF = $(ROOT_DIR)/config/odoo.local.conf

# desenvolvimento: um só processo (depurável, com auto-reload), limites largos
# para operações longas (restores, migrações) e gestor de BDs visível
define ODOO_CONF_DEV
workers = 0
max_cron_threads = 1
limit_time_cpu = 3600
limit_time_real = 3600
limit_memory_soft = 2147483648
limit_memory_hard = 4294967296
list_db = True
endef

# produção: vários processos (ODOO_WORKERS), websocket na porta gevent (8072
# no container), limites que matam pedidos presos e gestor de BDs escondido
define ODOO_CONF_PROD
workers = $(ODOO_WORKERS)
max_cron_threads = 2
gevent_port = 8072
limit_time_cpu = 600
limit_time_real = 1200
limit_memory_soft = 2147483648
limit_memory_hard = 2684354560
list_db = False
endef

define ODOO_CONF_CONTENT
# GERADO automaticamente pelo make a partir do .env — NÃO editar aqui.
# Para mudar uma opção: no .env (e make restart) ou, para fixar um valor à mão
# ou usar uma opção que o .env não cobre, em config/odoo.local.conf — as
# opções de lá têm prioridade e o make nunca as apaga.
# Ambiente: $(if $(PROD),produção,desenvolvimento) (ENVIRONMENT no .env)
[options]
admin_passwd = $(call env,ADMIN_PASSWD)
db_host = $(DB_HOST_EFF)
db_port = $(DB_PORT_EFF)
db_user = $(call env,POSTGRES_USER)
db_password = $(call env,POSTGRES_PASSWORD)
addons_path = $(ADDONS_PATH)
data_dir = /var/lib/odoo
proxy_mode = $(ODOO_PROXY_MODE)
$(if $(PROD),$(ODOO_CONF_PROD),$(ODOO_CONF_DEV))
endef
export ODOO_CONF_CONTENT

# config/odoo.local.conf — criado uma vez pelo init, depois é do utilizador
define ODOO_LOCAL_CONF_TEMPLATE
# config/odoo.local.conf — as TUAS opções do odoo.conf. O make nunca altera
# nem apaga este ficheiro (a pasta config/ não vai para o git).
#
# O config/odoo.conf é gerado a partir do .env em cada make up / make restart.
# Cada opção que escrevas aqui, na secção [options], substitui a gerada com o
# mesmo nome; as que lá não existam são acrescentadas. Para aplicar: make restart.
#
# Exemplos — tira o # para activar:
[options]
# workers = 4
# max_cron_threads = 2
# limit_time_real = 1800
# smtp_server = smtp.exemplo.com
# smtp_port = 587
# smtp_ssl = starttls
# smtp_user = odoo@exemplo.com
# smtp_password = segredo
# email_from = odoo@exemplo.com
endef
export ODOO_LOCAL_CONF_TEMPLATE

# newline literal (para gerar ficheiros multi-linha com foreach)
define newline


endef

# config/docker-compose.addons.yml — um bind mount por pasta de ADDONS_PATHS.
# create_host_path:false → se a pasta não existir, falha em vez de montar vazio.
define ADDONS_COMPOSE_CONTENT
# GERADO automaticamente pelo make a partir de ADDONS_PATHS no .env — NÃO editar.
services:
  odoo:
    volumes:
$(subst $(newline)$(space),$(newline),$(foreach p,$(ADDONS_PATHS),      - type: bind$(newline)         source: $(call addons_abs,$(p))$(newline)         target: $(call addons_mnt,$(p))$(newline)         bind:$(newline)           create_host_path: false$(newline)))
endef
export ADDONS_COMPOSE_CONTENT

# .vscode/launch.json — attach ao debugpy com um pathMapping por pasta de addons
define LAUNCH_JSON_CONTENT
{
  // GERADO automaticamente pelo make (make up / make conf) — NÃO editar.
  // Debug Python do Odoo: `make debug` e depois F5 com a configuração "Odoo".
  "version": "0.2.0",
  "configurations": [
    {
      "name": "Odoo",
      "type": "debugpy",
      "request": "attach",
      "connect": { "host": "localhost", "port": $(call env,ODOO_DEBUG_PORT) },
      "justMyCode": false,
      "pathMappings": [
$(subst $(newline)$(space),$(newline),$(foreach m,$(LAUNCH_MAP),        { "localRoot": "$(firstword $(subst =, ,$(m)))", "remoteRoot": "$(lastword $(subst =, ,$(m)))" },$(newline)))]]
      ]
    }
  ]
}
endef
export LAUNCH_JSON_CONTENT

.PHONY: conf
conf: init
	@echo "$$ODOO_CONF_CONTENT" > $(ROOT_DIR)/config/odoo.conf.gerado
	lc="$(ODOO_LOCAL_CONF)"; [ -f "$$lc" ] || lc=/dev/null
	awk -f $(ROOT_DIR)/scripts/merge_conf.awk "$$lc" $(ROOT_DIR)/config/odoo.conf.gerado > $(ROOT_DIR)/config/odoo.conf
	rm -f $(ROOT_DIR)/config/odoo.conf.gerado
	mkdir -p $(ROOT_DIR)/.vscode
	# remove a vírgula do último pathMapping (JSON não aceita vírgula final)
	echo "$$LAUNCH_JSON_CONTENT" | sed -e ':a' -e 'N' -e '$$!ba' -e 's/},\n\]\]/}/' -e 's/\]\]//' > $(ROOT_DIR)/.vscode/launch.json

# decide a imagem de partida do build e imprime-a (stdout): a publicada no
# GHCR, se acessível (actualizada com docker pull), senão "base" (build local).
# Mensagens e o progresso do pull vão para stderr para não contaminarem o valor.
.PHONY: _base-image
_base-image:
	@if [ "$(BASE_IMAGE)" = "local" ]; then echo base; exit 0; fi
	# consulta rápida ao registo (só metadados, com limite de tempo) antes do pull
	reach() { if command -v timeout >/dev/null 2>&1; then timeout 20 docker buildx imagetools inspect "$$@" "$(BASE_IMAGE)"; else docker buildx imagetools inspect "$$@" "$(BASE_IMAGE)"; fi; }
	remote="$$(reach --format '{{.Manifest.Digest}}' 2>/dev/null || true)"
	if [ -n "$$remote" ]; then
		# já temos esta exacta imagem? (o digest do índice fica em RepoDigests) → nada a descarregar
		have="$$(docker image inspect --format '{{join .RepoDigests ","}}' "$(BASE_IMAGE)" 2>/dev/null || true)"
		case "$$have" in *"$$remote"*) echo "$(BASE_IMAGE)"; exit 0;; esac
		printf "$(C_CYAN)→ a descarregar a imagem base $(BASE_IMAGE)$(C_RESET) $(C_DIM)(só na 1ª vez e quando há release nova; pode demorar alguns minutos)$(C_RESET)\n" >&2
		if docker pull "$(BASE_IMAGE)" >&2; then
			echo "$(BASE_IMAGE)"; exit 0
		fi
		printf "$(C_YELL)! a descarga de $(BASE_IMAGE) falhou$(C_RESET)\n" >&2
	fi
	# sem acesso ao registo (ou pull falhado): cópia local se existir, senão build local
	if docker image inspect "$(BASE_IMAGE)" >/dev/null 2>&1; then
		printf "$(C_YELL)! não foi possível actualizar $(BASE_IMAGE) (sem rede?) — a usar a cópia local$(C_RESET)\n" >&2
		echo "$(BASE_IMAGE)"
	else
		printf "$(C_YELL)! imagem base $(BASE_IMAGE) não acessível — a construir localmente a partir da imagem oficial (demora mais; BASE_IMAGE=local no .env para não voltar a tentar)$(C_RESET)\n" >&2
		echo base
	fi

# constrói a imagem deste ambiente ($(ODOO_IMAGE)) a partir da imagem base escolhida
.PHONY: build
build: guard check-env  ## (Re)constrói a imagem Odoo deste ambiente (faz-se sozinho no make up)
	@BASE="$$($(MAKE) --no-print-directory _base-image)"
	printf "$(C_CYAN)→ a preparar a imagem $(ODOO_IMAGE) $(C_DIM)(base: $$BASE)$(C_RESET)\n"
	BASE_IMAGE_EFFECTIVE="$$BASE" $(COMPOSE) build odoo

# garante que a imagem deste ambiente existe (constrói na 1ª vez)
.PHONY: ensure-image
ensure-image: guard check-env
	@if ! docker image inspect $(ODOO_IMAGE) >/dev/null 2>&1; then
		printf "$(C_CYAN)→ 1ª utilização deste ambiente ($(ODOO_IMAGE))$(C_RESET)\n"
		$(MAKE) --no-print-directory build
	fi

# ═════════════════════════════════════════════════════════════════════
# Ambiente
# ═════════════════════════════════════════════════════════════════════
.PHONY: up
up: guard check-env conf _check-project  ## Sobe o ambiente completo (Odoo + Postgres) — 1ª vez demora
	@$(MAKE) --no-print-directory build
	printf "$(C_CYAN)→ $(if $(DB_EXTERNAL),a ligar ao Postgres em $(DB_EXTERNAL):$(DB_PORT),a subir o Postgres)$(C_RESET)\n"
	$(DB_START)
	if ! $(PSQL) -d "$(DB)" -tAc "SELECT 1 FROM information_schema.tables WHERE table_name='ir_module_module'" 2>/dev/null | grep -q 1; then
		printf "$(C_CYAN)→ BD $(DB) não existe — a inicializar em modo $(EDITION), $(DEMO_LABEL) (demora uns minutos)$(C_RESET)\n"
		$(RUN_ODOO) odoo -d $(DB) -i $(INIT_MODULES) $(DEMO_FLAG) --stop-after-init --log-level warn
	fi
	printf "$(C_CYAN)→ a subir o Odoo$(C_RESET)\n"
	$(COMPOSE) up -d odoo
	$(MAKE) --no-print-directory _watch-start
	if [ -n "$(PROD)" ]; then
		printf "\n$(C_GREEN)✓ produção a correr$(C_RESET) (Odoo $(ODOO_VERSION) $(EDITION) · BD: $(DB) · $(ODOO_WORKERS) workers)\n"
		printf "  reverse proxy: $(C_BOLD)/$(C_RESET) → $(BIND_ADDRESS):$(ODOO_PORT)   $(C_BOLD)/websocket$(C_RESET) → $(BIND_ADDRESS):$(ODOO_GEVENT_PORT)$(if $(DOCKER_NETWORK), $(C_DIM)(ou na rede $(DOCKER_NETWORK): $(ODOO_ALIAS):8069 e $(ODOO_ALIAS):8072)$(C_RESET),)\n"
	else
		printf "\n$(C_GREEN)✓ ambiente pronto$(C_RESET) → $(C_BOLD)http://localhost:$(ODOO_PORT)$(C_RESET)  (Odoo $(ODOO_VERSION) $(EDITION) · BD: $(DB) · login: admin / admin)\n"
	fi

# recusa comandos só de desenvolvimento quando ENVIRONMENT=prod
.PHONY: _dev-only
_dev-only:
	@if [ -n "$(PROD)" ]; then
		printf "$(C_RED)✗ não disponível em produção (ENVIRONMENT=prod no .env)$(C_RESET) $(C_DIM)— depuração e actualização automática só em desenvolvimento$(C_RESET)\n"
		exit 1
	fi

.PHONY: debug
debug: guard check-env _dev-only conf ensure-image _check-project  ## Sobe com debugpy à escuta (attach do VS Code — config "Odoo" — ou do PyCharm — make pycharm)
	@printf "$(C_CYAN)→ a subir em modo debug (debugpy em :$(call env,ODOO_DEBUG_PORT), sem auto-reload)$(C_RESET)\n"
	$(DB_START)
	ODOO_DEBUG=1 ODOO_DEV=qweb,xml $(COMPOSE) -f $(ROOT_DIR)/docker-compose.debug.yml up -d odoo
	$(MAKE) --no-print-directory _watch-start
	printf "$(C_GREEN)✓ debugpy à escuta em :$(call env,ODOO_DEBUG_PORT)$(C_RESET) — VS Code: F5 com a config \"Odoo\" · PyCharm: configuração \"Attach to DAP\" (make pycharm mostra os valores)\n"
	printf "$(C_DIM)  nota: o auto-reload fica desligado em debug; make up volta ao modo normal$(C_RESET)\n"

.PHONY: pycharm
pycharm: check-env  ## Mostra como ligar o PyCharm ao make debug (configuração "Attach to DAP" com os caminhos deste ambiente)
	@printf "$(C_BOLD)PyCharm → depurar o Odoo que corre no Docker$(C_RESET) $(C_DIM)(PyCharm 2026.1 ou mais recente, que fala com o debugpy)$(C_RESET)\n\n"
	printf "1. $(C_CYAN)make debug$(C_RESET)  — arranca o Odoo com o debugpy à escuta em localhost:$(call env,ODOO_DEBUG_PORT)\n"
	printf "2. Em PyCharm: $(C_BOLD)Run → Edit Configurations → + → Attach to DAP$(C_RESET) e preenche:\n"
	printf "     Name:            Odoo\n"
	printf "     Remote address:  host $(C_BOLD)localhost$(C_RESET)   port $(C_BOLD)$(call env,ODOO_DEBUG_PORT)$(C_RESET)\n"
	printf "     Path Mappings (Local Root Path → Remote Root Path), um por linha:\n"
	for m in $(LAUNCH_MAP); do printf "       %-45s → %s\n" "$${m%%=*}" "$${m#*=}"; done
	printf "     $(C_DIM)Store as project file (opcional): guarda em .idea/runConfigurations para reutilizar$(C_RESET)\n"
	printf "3. $(C_BOLD)Debug$(C_RESET) (Shift+F9) com a configuração \"Odoo\" — os breakpoints funcionam em todas as pastas de addons acima.\n"
	printf "   Para apanhar o próprio arranque do servidor: ODOO_WAIT=1 no .env antes do make debug.\n\n"
	printf "$(C_DIM)Nota: em versões do PyCharm anteriores à 2026.1 não existe \"Attach to DAP\"; nessas, o ambiente serve na mesma para editar, instalar e actualizar módulos (make install/update, make logs, AUTO_UPDATE), mas a depuração passo a passo não está disponível.$(C_RESET)\n"
	printf "$(C_DIM)Repositórios em repos/: o PyCharm detecta-os sozinho (Settings → Version Control → Directory Mappings).$(C_RESET)\n"

.PHONY: down
down: guard init  ## Pára o ambiente (os dados persistem nos volumes)
	@$(COMPOSE) down
	printf "$(C_GREEN)✓ parado$(C_RESET) (make up para voltar — os dados mantêm-se)\n"

.PHONY: restart
restart: guard check-env conf  ## Reinicia o servidor Odoo (aplica mudanças do .env)
	@$(COMPOSE) up -d --force-recreate odoo
	$(MAKE) --no-print-directory _watch-start
	printf "$(C_GREEN)✓ odoo reiniciado$(C_RESET)\n"

# arranca (ou reinicia) o observador de módulos dentro do container odoo,
# em segundo plano, quando AUTO_UPDATE está definido no .env. Corre no mesmo
# container para ver exactamente as mesmas pastas de addons que o servidor.
.PHONY: _watch-start
_watch-start:
	@if [ -n "$(AUTO_UPDATE)" ] && [ -z "$(PROD)" ]; then
		$(COMPOSE) exec -T odoo sh -c 'p=$$(cat $(WATCH_PID) 2>/dev/null); [ -n "$$p" ] && kill "$$p" 2>/dev/null; exit 0'
		$(COMPOSE) exec -d odoo python3 /mnt/scripts/watch_update.py --db "$(DB)" $(AUTO_UPDATE)
		printf "$(C_CYAN)→ actualização automática activa para: $(C_BOLD)$(AUTO_UPDATE)$(C_RESET) $(C_DIM)(AUTO_UPDATE no .env; registo em make logs)$(C_RESET)\n"
	fi

.PHONY: watch
watch: guard check-env _dev-only  ## Observa módulos e actualiza-os a cada alteração, em primeiro plano (MODULE=a,b; sem MODULE usa AUTO_UPDATE)
	@MODS="$(if $(MODULE),$(MODULE),$(AUTO_UPDATE))"
	test -n "$$MODS" || { printf "$(C_RED)✗ uso: make watch MODULE=<nome[,nome…]>$(C_RESET) $(C_DIM)(ou define AUTO_UPDATE no .env)$(C_RESET)\n"; exit 1; }
	$(COMPOSE) ps --status running odoo 2>/dev/null | grep -q odoo || { printf "$(C_RED)✗ o ambiente não está a correr$(C_RESET) — make up primeiro\n"; exit 1; }
	printf "$(C_CYAN)→ a observar $$MODS na BD $(DB) (Ctrl-C para parar)$(C_RESET)\n"
	$(COMPOSE) exec odoo python3 /mnt/scripts/watch_update.py --db "$(DB)" --foreground $$MODS || true
	[ -z "$(AUTO_UPDATE)" ] || printf "$(C_DIM)  para voltar a ter a actualização automática em segundo plano: make restart$(C_RESET)\n"

.PHONY: watch-stop
watch-stop: guard init  ## Pára a actualização automática em segundo plano (até ao próximo make up/restart)
	@$(COMPOSE) exec -T odoo sh -c 'p=$$(cat $(WATCH_PID) 2>/dev/null); if [ -n "$$p" ] && kill "$$p" 2>/dev/null; then echo parada; else echo "não estava a correr"; fi' 2>/dev/null || echo "o ambiente não está a correr"

.PHONY: logs
logs: guard init  ## Segue os logs do Odoo (Ctrl-C para sair)
	@$(COMPOSE) logs -f --tail=100 odoo

.PHONY: logs-db
logs-db: guard init  ## Segue os logs do Postgres
	@if [ -n "$(DB_EXTERNAL)" ]; then
		printf "$(C_DIM)este ambiente usa o Postgres em $(DB_EXTERNAL) (DB_HOST no .env) — os logs estão onde ele corre (no ambiente que o serve: make logs-db)$(C_RESET)\n"
		exit 0
	fi
	$(COMPOSE) logs -f --tail=100 db

.PHONY: status
status: guard init  ## Estado do ambiente (versão, BD activa, containers)
	@printf "$(C_BOLD)Ambiente$(C_RESET)\n"
	printf "  $(C_DIM)Modo:$(C_RESET)      $(if $(PROD),$(C_BOLD)produção$(C_RESET) $(C_DIM)($(ODOO_WORKERS) workers; websocket em $(BIND_ADDRESS):$(ODOO_GEVENT_PORT))$(C_RESET),desenvolvimento) $(C_DIM)(ENVIRONMENT no .env)$(C_RESET)\n"
	printf "  $(C_DIM)Odoo:$(C_RESET)      $(ODOO_VERSION) $(EDITION)$(if $(ENTERPRISE_FOUND), $(C_DIM)(web_enterprise em $(patsubst %/web_enterprise/__manifest__.py,%,$(ENTERPRISE_FOUND)))$(C_RESET),)\n"
	printf "  $(C_DIM)Demo:$(C_RESET)      $(if $(filter 1,$(ODOO_DEMO)),sim,não) $(C_DIM)(ODOO_DEMO — só BDs novas e make install)$(C_RESET)\n"
	if [ -n "$(AUTO_UPDATE)" ]; then
		if $(COMPOSE) exec -T odoo sh -c 'p=$$(cat $(WATCH_PID) 2>/dev/null); [ -n "$$p" ] && [ -d /proc/$$p ]' >/dev/null 2>&1; then w="a correr"; else w="parada — make restart"; fi
		printf "  $(C_DIM)Auto-update:$(C_RESET) $(AUTO_UPDATE) $(C_DIM)($$w; AUTO_UPDATE no .env)$(C_RESET)\n"
	else
		printf "  $(C_DIM)Auto-update:$(C_RESET) desligada $(C_DIM)(AUTO_UPDATE=a,b no .env para actualizar módulos a cada alteração)$(C_RESET)\n"
	fi
	printf "  $(C_DIM)Imagem:$(C_RESET)    $(ODOO_IMAGE) $(C_DIM)(base: $(if $(filter local,$(BASE_IMAGE)),build local a partir da imagem oficial,$(BASE_IMAGE)$(comma) com fallback para build local))$(C_RESET)\n"
	printf "  $(C_DIM)Projecto:$(C_RESET)  $(PROJECT) $(C_DIM)(pasta: $(ROOT_DIR))$(C_RESET)\n"
	printf "  $(C_DIM)BD activa:$(C_RESET) $(call env,ODOO_DB)\n"
	printf "  $(C_DIM)URL:$(C_RESET)       http://localhost:$(ODOO_PORT) $(C_DIM)(portas publicadas em $(BIND_ADDRESS)$(if $(filter 127.0.0.1,$(BIND_ADDRESS)): só esta máquina,$(if $(filter 0.0.0.0,$(BIND_ADDRESS)): toda a rede — BIND_ADDRESS=127.0.0.1 no .env limita à máquina,)))$(C_RESET)\n"
	if [ -n "$(DB_EXTERNAL)" ]; then
		printf "  $(C_DIM)Postgres:$(C_RESET)  de outro sítio: $(DB_EXTERNAL):$(DB_PORT) $(C_DIM)(DB_HOST no .env — este ambiente não tem Postgres próprio)$(C_RESET)\n"
	else
		printf "  $(C_DIM)Postgres:$(C_RESET)  próprio, $(DB_ALIAS) $(C_DIM)($(if $(call env,POSTGRES_PORT),publicado em $(BIND_ADDRESS):$(call env,POSTGRES_PORT),só na rede Docker — make psql; POSTGRES_PORT no .env para publicar))$(C_RESET)\n"
	fi
	if [ -n "$(DOCKER_NETWORK)" ]; then
		printf "  $(C_DIM)Rede:$(C_RESET)      $(DOCKER_NETWORK) $(C_DIM)(partilhada) — Odoo como $(ODOO_ALIAS)$(if $(DB_EXTERNAL),, e Postgres como $(DB_ALIAS))$(C_RESET)\n"
		$(if $(DB_EXTERNAL),,printf "  $(C_DIM)           para outro ambiente usar este Postgres, no .env dele: DOCKER_NETWORK=$(DOCKER_NETWORK) DB_HOST=$(DB_ALIAS) e as mesmas credenciais$(C_RESET)\n")
	fi
	printf "  $(C_DIM)odoo.conf:$(C_RESET) gerado do .env$$(grep -qE '^[[:space:]]*[A-Za-z_]+[[:space:]]*[=:]' $(ODOO_LOCAL_CONF) 2>/dev/null && echo ' + as tuas opções em config/odoo.local.conf' || echo ' (sem alterações em config/odoo.local.conf)')\n"
	printf "\n$(C_BOLD)Pastas de addons$(C_RESET) $(C_DIM)(host → container, pela ordem do addons_path)$(C_RESET)\n"
	$(if $(ENTERPRISE_DIR),printf "  %s → /mnt/enterprise $(C_DIM)(enterprise)$(C_RESET)\n" "$(ENTERPRISE_DIR)",)
	for m in $(ADDONS_MAP); do printf "  %s → %s\n" "$${m%%=*}" "$${m#*=}"; done
	printf "\n$(C_BOLD)Dependências python dos módulos$(C_RESET) $(C_DIM)(requirements.txt instalados na imagem)$(C_RESET)\n"
	grep '^# --- ' $(ADDONS_REQ) 2>/dev/null | sed 's/^# --- /  /' || true
	grep -q '^# --- ' $(ADDONS_REQ) 2>/dev/null || printf "  $(C_DIM)(nenhum requirements.txt encontrado)$(C_RESET)\n"
	printf "\n$(C_BOLD)Containers$(C_RESET)\n"
	$(COMPOSE) ps

.PHONY: destroy
destroy: guard check-env  ## APAGA o ambiente da versão actual: containers + volumes + BDs (confirmação)
	@if [ -n "$(DB_EXTERNAL)" ]; then
		printf "$(C_DIM)nota: as bases de dados vivem no Postgres em $(DB_EXTERNAL) e NÃO são apagadas — só o filestore e os containers deste ambiente$(C_RESET)\n"
	elif [ -n "$(DOCKER_NETWORK)" ]; then
		printf "$(C_YELL)! o Postgres deste ambiente pode estar a ser usado por outros ambientes na rede $(DOCKER_NETWORK) (DB_HOST=$(DB_ALIAS)) — também perdem as BDs$(C_RESET)\n"
	fi
	if [ -n "$(PROD)" ]; then
		read -p "PRODUÇÃO: apagar containers e TODOS os dados de $(PROJECT)? Escreve o nome do projecto ($(PROJECT)) para confirmar: " c
		[ "$$c" = "$(PROJECT)" ] || { echo "abortado"; exit 1; }
	else
		read -p "Apagar containers e TODOS os dados (BDs + filestore) do Odoo $(ODOO_VERSION)? [y/N] " c
		[ "$$c" = "y" ] || { echo "abortado"; exit 1; }
	fi
	$(COMPOSE) down -v --remove-orphans
	printf "$(C_GREEN)✓ ambiente $(PROJECT) destruído$(C_RESET) (os outros ambientes não foram tocados)\n"

# ═════════════════════════════════════════════════════════════════════
# Backups
# ═════════════════════════════════════════════════════════════════════
.PHONY: backup
backup: guard check-env conf ensure-image  ## Backup da BD em zip formato Odoo (FILESTORE=0 → sem filestore; DB=<nome> outra BD)
	@$(DB_START)
	DBNAME="$(DB)"
	if [ "$$($(PSQL) -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname='$$DBNAME'")" != "1" ]; then
		printf "$(C_RED)✗ a BD $$DBNAME não existe$(C_RESET) (vê as existentes com: make db-list)\n"
		exit 1
	fi
	mkdir -p $(BACKUP_ABS)
	NAME="$(if $(BACKUP_NAME),$(BACKUP_NAME),$${DBNAME}_$$(date +%Y%m%d_%H%M%S)$(if $(filter 0,$(FILESTORE)),_sem-filestore,).zip)"
	printf "$(C_CYAN)→ a criar backup $$NAME $(if $(filter 0,$(FILESTORE)),(sem filestore),(com filestore)) — pode demorar$(C_RESET)\n"
	$(EXEC_DB) pg_dump -U $(PGUSER) --no-owner "$$DBNAME" \
		| $(COMPOSE) run --rm -T --no-deps --user root \
			-v $(BACKUP_ABS):/backup \
			-e BACKUP_UID=$$(id -u) -e BACKUP_GID=$$(id -g) \
			odoo python3 /mnt/scripts/backup_util.py zip "/backup/$$NAME" "$$DBNAME" "$(FILESTORE)" "$(ODOO_VERSION)" "$(POSTGRES_VERSION)"
	test $${PIPESTATUS[0]} -eq 0 || { rm -f "$(BACKUP_ABS)/$$NAME"; printf "$(C_RED)✗ pg_dump falhou$(C_RESET)\n"; exit 1; }
	printf "$(C_GREEN)✓ backup criado:$(C_RESET) $(BACKUP_ABS)/$$NAME ($$(du -h "$(BACKUP_ABS)/$$NAME" | cut -f1))\n"
	printf "$(C_DIM)  formato zip padrão do Odoo — restaurável com make restore ou pela UI do Odoo$(C_RESET)\n"

.PHONY: backup-list
backup-list: init  ## Lista os backups existentes
	@ls -lht $(BACKUP_ABS)/*.zip 2>/dev/null || printf "$(C_DIM)(nenhum backup em $(BACKUP_ABS) — cria um com: make backup)$(C_RESET)\n"

.PHONY: restore
restore: guard check-env conf  ## Restaura um backup (FILE=<.zip|.sql|.dump> [DB=nome]) — a BD fica activa
	@test -n "$(FILE)" || { printf "$(C_RED)✗ uso: make restore FILE=backups/<ficheiro>.zip [DB=nome]$(C_RESET)\n"; exit 1; }
	test -f "$(FILE)" || { printf "$(C_RED)✗ ficheiro não encontrado: $(FILE)$(C_RESET)\n"; exit 1; }
	$(MAKE) --no-print-directory ensure-image
	SRC="$$(cd "$$(dirname "$(FILE)")" && pwd)/$$(basename "$(FILE)")"
	DBNAME="$(DB)"
	printf "$(C_CYAN)→ restore de $(FILE) para a BD $$DBNAME$(C_RESET)\n"
	$(DB_START)
	# produção: substituir uma BD existente exige escrever o nome dela
	if [ -n "$(PROD)" ] && [ "$$($(PSQL) -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname='$$DBNAME'")" = "1" ]; then
		read -p "PRODUÇÃO: a BD $$DBNAME existe e vai ser SUBSTITUÍDA. Escreve o nome da BD para confirmar: " c
		[ "$$c" = "$$DBNAME" ] || { echo "abortado"; exit 1; }
	fi
	$(COMPOSE) stop odoo 2>/dev/null || true
	$(PSQL) -d postgres -q -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='$$DBNAME' AND pid<>pg_backend_pid();" >/dev/null 2>&1 || true
	$(PSQL) -d postgres -q -c "DROP DATABASE IF EXISTS \"$$DBNAME\";"
	$(PSQL) -d postgres -q -c "CREATE DATABASE \"$$DBNAME\" OWNER \"$(PGUSER)\";"
	case "$$SRC" in
	*.zip)
		$(COMPOSE) run --rm -T --no-deps -v "$$SRC":/backup.zip:ro odoo python3 /mnt/scripts/backup_util.py check /backup.zip
		printf "$(C_CYAN)→ a importar dump.sql (streaming — pode demorar)$(C_RESET)\n"
		$(COMPOSE) run --rm -T --no-deps -v "$$SRC":/backup.zip:ro odoo python3 /mnt/scripts/backup_util.py cat /backup.zip dump.sql \
			| $(PSQL) -q -d "$$DBNAME" -v ON_ERROR_STOP=0 >/dev/null
		test $${PIPESTATUS[0]} -eq 0 || { printf "$(C_RED)✗ leitura do zip falhou$(C_RESET)\n"; exit 1; }
		if $(COMPOSE) run --rm -T --no-deps -v "$$SRC":/backup.zip:ro odoo python3 /mnt/scripts/backup_util.py has-filestore /backup.zip; then
			printf "$(C_CYAN)→ a repor o filestore$(C_RESET)\n"
			$(COMPOSE) run --rm -T --no-deps --user root -v "$$SRC":/backup.zip:ro odoo python3 /mnt/scripts/backup_util.py extract-filestore /backup.zip "$$DBNAME"
		else
			printf "$(C_DIM)— zip sem filestore (backup só-BD)$(C_RESET)\n"
		fi
		;;
	*.sql)
		printf "$(C_CYAN)→ a importar $$SRC$(C_RESET)\n"
		cat "$$SRC" | $(PSQL) -q -d "$$DBNAME" -v ON_ERROR_STOP=0 >/dev/null
		test $${PIPESTATUS[0]} -eq 0 || { printf "$(C_RED)✗ leitura do .sql falhou$(C_RESET)\n"; exit 1; }
		;;
	*.dump)
		printf "$(C_CYAN)→ a importar $$SRC (pg_restore)$(C_RESET)\n"
		$(EXEC_DB) pg_restore -U $(PGUSER) -d "$$DBNAME" --no-owner < "$$SRC" || true
		;;
	*)
		printf "$(C_RED)✗ formato não suportado (usa .zip do Odoo, .sql ou .dump)$(C_RESET)\n"
		exit 1
		;;
	esac
	if [ "$(NEUTRALIZE_EFF)" = "1" ]; then
		printf "$(C_CYAN)→ a neutralizar a BD para dev (crons + email desligados; NEUTRALIZE=0 evita)$(C_RESET)\n"
		$(PSQL) -d "$$DBNAME" -q -c "UPDATE ir_cron SET active = false;" 2>/dev/null || true
		$(PSQL) -d "$$DBNAME" -q -c "UPDATE ir_mail_server SET active = false;" 2>/dev/null || true
		$(PSQL) -d "$$DBNAME" -q -c "UPDATE fetchmail_server SET active = false;" 2>/dev/null || true
	fi
	if [ "$(RESTORE_START)" = "1" ]; then
		$(MAKE) --no-print-directory _set-env KEY=ODOO_DB VAL="$$DBNAME"
		$(COMPOSE) up -d odoo
		printf "$(C_GREEN)✓ BD $$DBNAME restaurada e activa$(C_RESET) → http://localhost:$(ODOO_PORT)\n"
		printf "$(C_DIM)  se o backup vier de outra versão do código: make update MODULE=all$(C_RESET)\n"
	else
		printf "$(C_GREEN)✓ BD $$DBNAME restaurada no ambiente Odoo $(ODOO_VERSION)$(C_RESET) $(C_DIM)(servidor não arrancado)$(C_RESET)\n"
	fi

# grava KEY=VAL no .env (ex.: a BD activa) — sed portável (Linux e macOS)
.PHONY: _set-env
_set-env:
	@if grep -qE '^[[:space:]]*$(KEY)[[:space:]]*=' $(ENV_FILE); then
		sed -E 's|^[[:space:]]*$(KEY)[[:space:]]*=.*|$(KEY)=$(VAL)|' $(ENV_FILE) > $(ENV_FILE).tmp && mv $(ENV_FILE).tmp $(ENV_FILE)
	else
		echo "$(KEY)=$(VAL)" >> $(ENV_FILE)
	fi
	printf "$(C_DIM)— $(KEY)=$(VAL) gravado no .env$(C_RESET)\n"

# ═════════════════════════════════════════════════════════════════════
# Bases de dados
# ═════════════════════════════════════════════════════════════════════
.PHONY: db-list
db-list: guard check-env  ## Lista as bases de dados desta versão
	@$(DB_START_QUIET)
	$(PSQL) -d postgres -tAc "SELECT datname FROM pg_database WHERE NOT datistemplate AND datname <> 'postgres' ORDER BY 1"

.PHONY: db-use
db-use: guard check-env  ## Muda a BD activa (DB=<nome>) sem restaurar nada
	@test -n "$(DB_FROM_CLI)" || { printf "$(C_RED)✗ uso: make db-use DB=<nome>$(C_RESET)\n"; exit 1; }
	$(DB_START)
	if [ "$$($(PSQL) -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname='$(DB)'")" != "1" ]; then
		printf "$(C_RED)✗ a BD $(DB) não existe$(C_RESET) (make db-list)\n"
		exit 1
	fi
	$(MAKE) --no-print-directory _set-env KEY=ODOO_DB VAL="$(DB)"
	$(COMPOSE) up -d odoo
	printf "$(C_GREEN)✓ BD activa: $(DB)$(C_RESET) → http://localhost:$(ODOO_PORT)\n"

.PHONY: db-drop
db-drop: guard check-env  ## Apaga uma BD e o seu filestore (DB=<nome>) — pede confirmação
	@test -n "$(DB_FROM_CLI)" || { printf "$(C_RED)✗ uso: make db-drop DB=<nome>$(C_RESET)\n"; exit 1; }
	if [ -n "$(PROD)" ]; then
		read -p "PRODUÇÃO: apagar DEFINITIVAMENTE a base de dados $(DB)? Escreve o nome da BD para confirmar: " c
		[ "$$c" = "$(DB)" ] || { echo "abortado"; exit 1; }
	else
		read -p "Apagar DEFINITIVAMENTE a base de dados $(DB)? [y/N] " c
		[ "$$c" = "y" ] || { echo "abortado"; exit 1; }
	fi
	$(DB_START)
	if [ "$(DB)" = "$(call env,ODOO_DB)" ]; then
		$(COMPOSE) stop odoo 2>/dev/null || true
		printf "$(C_YELL)! estás a apagar a BD activa — depois corre make up (recria) ou make db-use DB=<outra>$(C_RESET)\n"
	fi
	$(PSQL) -d postgres -q -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='$(DB)' AND pid<>pg_backend_pid();" >/dev/null 2>&1 || true
	$(PSQL) -d postgres -q -c "DROP DATABASE IF EXISTS \"$(DB)\";"
	$(COMPOSE) run --rm -T --no-deps --user root odoo rm -rf /var/lib/odoo/filestore/$(DB) 2>/dev/null || true
	printf "$(C_GREEN)✓ BD $(DB) apagada$(C_RESET)\n"

.PHONY: psql
psql: guard check-env  ## Abre um terminal SQL (psql) na BD activa
	@$(DB_START)
	$(EXEC_DB_TTY) psql -U $(PGUSER) -d $(DB)

.PHONY: neutralize
neutralize: guard check-env  ## Desliga crons + servidores de email na BD (seguro para cópias de produção)
	@$(DB_START)
	$(PSQL) -d "$(DB)" -q -c "UPDATE ir_cron SET active = false;" 2>/dev/null || true
	$(PSQL) -d "$(DB)" -q -c "UPDATE ir_mail_server SET active = false;" 2>/dev/null || true
	$(PSQL) -d "$(DB)" -q -c "UPDATE fetchmail_server SET active = false;" 2>/dev/null || true
	printf "$(C_GREEN)✓ BD $(DB) neutralizada$(C_RESET) (crons e email desligados)\n"

# ═════════════════════════════════════════════════════════════════════
# Odoo — módulos e shell
# ═════════════════════════════════════════════════════════════════════
.PHONY: shell
shell: guard check-env  ## Abre o odoo shell na BD activa (o ambiente tem de estar a correr)
	@$(COMPOSE) exec odoo odoo shell -d $(DB) --no-http

.PHONY: install
install: guard check-env conf  ## Instala módulo(s): MODULE=a,b,c
	@test -n "$(MODULE)" || { printf "$(C_RED)✗ uso: make install MODULE=<nome[,nome…]>$(C_RESET)\n"; exit 1; }
	$(MAKE) --no-print-directory ensure-image
	$(DB_START)
	$(RUN_ODOO) odoo -d $(DB) -i $(MODULE) $(DEMO_FLAG) --stop-after-init --log-level info
	$(COMPOSE) restart odoo 2>/dev/null && $(MAKE) --no-print-directory _watch-start || true
	printf "$(C_GREEN)✓ módulo(s) $(MODULE) instalado(s) na BD $(DB)$(C_RESET)\n"

.PHONY: update
update: guard check-env conf  ## Actualiza módulo(s): MODULE=a,b,c ou MODULE=all
	@test -n "$(MODULE)" || { printf "$(C_RED)✗ uso: make update MODULE=<nome[,nome…]|all>$(C_RESET)\n"; exit 1; }
	$(MAKE) --no-print-directory ensure-image
	$(DB_START)
	$(RUN_ODOO) odoo -d $(DB) -u $(MODULE) --stop-after-init --log-level info
	$(COMPOSE) restart odoo 2>/dev/null && $(MAKE) --no-print-directory _watch-start || true
	printf "$(C_GREEN)✓ módulo(s) $(MODULE) actualizado(s) na BD $(DB)$(C_RESET)\n"

# ── Bibliotecas Python dos módulos: make lib-add / lib-rm / lib-ls ──────────
# Onde: MODULE=<nome> (requirements.txt do módulo, procurado em todas as
# pastas de addons) ou IN=<pasta> (o requirements.txt dessa pasta, ex.: a raiz
# de um repo em repos/). Sem nenhum dos dois: addons/requirements.txt, as
# bibliotecas gerais do ambiente. Shell partilhado: define DIR e REQ.
define REQ_TARGET
	if [ -n "$(IN)" ]; then
		DIR="$(call addons_abs,$(IN))"
		[ -d "$$DIR" ] || { printf "$(C_RED)✗ pasta não existe: $$DIR$(C_RESET)\n"; exit 1; }
	elif [ -n "$(MODULE)" ]; then
		DIR=""
		for m in $(ADDONS_MAP); do
			if [ -f "$${m%%=*}/$(MODULE)/__manifest__.py" ]; then DIR="$${m%%=*}/$(MODULE)"; break; fi
		done
		test -n "$$DIR" || { printf "$(C_RED)✗ módulo $(MODULE) não encontrado em nenhuma pasta de addons$(C_RESET) $(C_DIM)(make status lista-as)$(C_RESET)\n"; exit 1; }
	else
		DIR="$(ROOT_DIR)/addons"
	fi
	REQ="$$DIR/requirements.txt"
endef

# nome normalizado de um pacote (PEP 503: minúsculas, [-_.] → -), sem versão/extras
define PKG_NORM_AWK
function norm(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]*([=<>!~;@\[ ].*)?$$/, "", s); gsub(/[-_.]+/, "-", s); return tolower(s) }
endef

# PKG=a,b==1.0 → array bash com uma especificação por elemento (sem espaços)
define PKG_ARRAY
	test -n "$(PKG)" || { printf "$(C_RED)✗ falta PKG=<pacote[,pacote…]>$(C_RESET) $(C_DIM)(ex.: PKG=requests ou PKG=xlrd==2.0.1,pyyaml; com > ou < usa aspas: \"PKG=pkg>=1\")$(C_RESET)\n"; exit 1; }
	test -z "$(word 2,$(PKG))" || { printf "$(C_RED)✗ PKG não pode ter espaços — separa os pacotes por vírgula: PKG=a,b$(C_RESET)\n"; exit 1; }
	specs=($(foreach s,$(subst $(comma),$(space),$(PKG)),'$(s)'))
endef

# a correr? (o container odoo existe e está up)
ODOO_RUNNING = $(COMPOSE) ps --status running odoo 2>/dev/null | grep -q odoo

.PHONY: lib-add
lib-add: check-env  ## Adiciona biblioteca(s) Python e instala-as: PKG=a,b==1.0 [MODULE=<m> | IN=<pasta>] (sem local: addons/requirements.txt)
	@$(PKG_ARRAY)
	$(REQ_TARGET)
	for spec in "$${specs[@]}"; do
		echo "$$spec" | grep -qE '^[A-Za-z0-9][A-Za-z0-9._-]*(\[[A-Za-z0-9,._ -]+\])?([=<>!~][^[:space:]]*)?$$' || { printf "$(C_RED)✗ especificação inválida: $$spec$(C_RESET) $(C_DIM)(ex.: requests, requests==2.32.3, pkg[extra]>=1)$(C_RESET)\n"; exit 1; }
	done
	if [ ! -f "$$REQ" ]; then
		printf "# Bibliotecas Python — geridas com make lib-add / make lib-rm\n" > "$$REQ"
		printf "$(C_GREEN)✓ criado $$REQ$(C_RESET)\n"
	fi
	for spec in "$${specs[@]}"; do
		# substitui a linha do mesmo pacote (qualquer versão) ou acrescenta no fim
		awk -v spec="$$spec" '$(PKG_NORM_AWK)
			BEGIN { n = norm(spec) }
			!/^[[:space:]]*(#|$$)/ && norm($$0) == n { if (!done) { print spec; done = 1 }; next }
			{ print }
			END { if (!done) print spec }' "$$REQ" > "$$REQ.tmp" && mv "$$REQ.tmp" "$$REQ"
	done
	printf "$(C_GREEN)✓ $(PKG) em $$REQ$(C_RESET)\n"
	$(MAKE) --no-print-directory init
	if $(ODOO_RUNNING); then
		printf "$(C_CYAN)→ a instalar no ambiente a correr…$(C_RESET)\n"
		$(COMPOSE) exec -T -u root odoo uv pip install --system --break-system-packages --no-cache "$${specs[@]}"
		$(COMPOSE) restart odoo >/dev/null 2>&1 && $(MAKE) --no-print-directory _watch-start
		printf "$(C_GREEN)✓ instalado e servidor reiniciado$(C_RESET) $(C_DIM)(o próximo make up grava-o na imagem)$(C_RESET)\n"
	else
		printf "$(C_DIM)  o ambiente não está a correr — instala-se no próximo make up (reconstrói a camada de dependências)$(C_RESET)\n"
	fi

.PHONY: lib-rm
lib-rm: check-env  ## Remove biblioteca(s) Python e desinstala-as: PKG=a,b [MODULE=<m> | IN=<pasta>] (sem local: de todos os requirements.txt)
	@$(PKG_ARRAY)
	$(MAKE) --no-print-directory init
	if [ -n "$(IN)$(MODULE)" ]; then
		$(REQ_TARGET)
		[ -f "$$REQ" ] || { printf "$(C_RED)✗ $$DIR não tem requirements.txt$(C_RESET)\n"; exit 1; }
		files="$$REQ"
	else
		# sem local: todos os requirements.txt das pastas de módulos
		files=$$(grep '^# --- ' $(ADDONS_REQ) 2>/dev/null | sed 's/^# --- //')
	fi
	to_uninstall=""
	for name in "$${specs[@]}"; do
		hit=0
		for f in $$files; do
			before=$$(wc -l < "$$f")
			awk -v name="$$name" '$(PKG_NORM_AWK)
				BEGIN { n = norm(name) }
				!/^[[:space:]]*(#|$$)/ && norm($$0) == n { next }
				{ print }' "$$f" > "$$f.tmp" && mv "$$f.tmp" "$$f"
			if [ "$$(wc -l < "$$f")" != "$$before" ]; then printf "$(C_GREEN)✓ $$name removido de $$f$(C_RESET)\n"; hit=1; fi
		done
		if [ $$hit = 1 ]; then to_uninstall="$$to_uninstall $$name"; else printf "$(C_YELL)! $$name não estava em $(if $(IN)$(MODULE),$$files,nenhum requirements.txt dos módulos)$(C_RESET)\n"; fi
	done
	$(MAKE) --no-print-directory init
	# só desinstala o que mais ninguém pede: nem outro requirements.txt de módulos
	# (config/requirements.addons.txt) nem a própria imagem base (requirements.txt do setup)
	go=""
	for name in $$to_uninstall; do
		if awk -v name="$$name" '$(PKG_NORM_AWK) BEGIN { n = norm(name) } !/^[[:space:]]*(#|$$)/ && norm($$0) == n { f = 1 } END { exit !f }' $(ADDONS_REQ); then
			printf "$(C_DIM)  $$name fica instalado: ainda é pedido por outro requirements.txt (make lib-ls)$(C_RESET)\n"
		elif [ -f $(ROOT_DIR)/requirements.txt ] && awk -v name="$$name" '$(PKG_NORM_AWK) BEGIN { n = norm(name) } !/^[[:space:]]*(#|$$)/ && norm($$0) == n { f = 1 } END { exit !f }' $(ROOT_DIR)/requirements.txt; then
			printf "$(C_DIM)  $$name fica instalado: faz parte da imagem base do setup$(C_RESET)\n"
		else
			go="$$go $$name"
		fi
	done
	if [ -n "$$go" ]; then
		if $(ODOO_RUNNING); then
			printf "$(C_CYAN)→ a desinstalar do ambiente a correr:$$go$(C_RESET)\n"
			$(COMPOSE) exec -T -u root odoo uv pip uninstall --system --break-system-packages $$go || true
			$(COMPOSE) restart odoo >/dev/null 2>&1 && $(MAKE) --no-print-directory _watch-start
			printf "$(C_GREEN)✓ desinstalado e servidor reiniciado$(C_RESET) $(C_DIM)(o próximo make up reconstrói a imagem já sem ele)$(C_RESET)\n"
		else
			printf "$(C_DIM)  o ambiente não está a correr — o próximo make up reconstrói a imagem já sem:$$go$(C_RESET)\n"
		fi
	fi

.PHONY: lib-ls
lib-ls: check-env  ## Lista as bibliotecas Python dos módulos e se estão instaladas (todas, ou MODULE=<m> | IN=<pasta>)
	@$(MAKE) --no-print-directory init
	installed=""
	if $(ODOO_RUNNING); then installed="$$($(COMPOSE) exec -T odoo uv pip freeze --system 2>/dev/null || true)"; fi
	show() {  # $$1 = requirements.txt
		printf "$(C_BOLD)%s$(C_RESET)\n" "$$1"
		grep -vE '^[[:space:]]*(#|$$)' "$$1" | while IFS= read -r line; do
			n=$$(echo "$$line" | awk '$(PKG_NORM_AWK) { print norm($$0) }')
			v=$$(echo "$$installed" | awk -F'==' -v n="$$n" '$(PKG_NORM_AWK) norm($$1) == n { print $$2; exit }')
			if [ -z "$$installed" ]; then printf "  %-40s\n" "$$line"
			elif [ -n "$$v" ]; then printf "  %-40s $(C_GREEN)instalado $$v$(C_RESET)\n" "$$line"
			else printf "  %-40s $(C_YELL)não instalado (make up para reconstruir a imagem)$(C_RESET)\n" "$$line"; fi
		done
		[ -s "$$1" ] && grep -qvE '^[[:space:]]*(#|$$)' "$$1" || printf "  $(C_DIM)(vazio)$(C_RESET)\n"
	}
	if [ -n "$(IN)$(MODULE)" ]; then
		$(REQ_TARGET)
		[ -f "$$REQ" ] && show "$$REQ" || printf "$(C_DIM)$$DIR não tem requirements.txt (make lib-add PKG=… $(if $(MODULE),MODULE=$(MODULE),IN=$(IN)) cria-o)$(C_RESET)\n"
	else
		files=$$(grep '^# --- ' $(ADDONS_REQ) 2>/dev/null | sed 's/^# --- //')
		[ -n "$$files" ] || printf "$(C_DIM)nenhum requirements.txt nas pastas de módulos (make lib-add PKG=… cria um)$(C_RESET)\n"
		for f in $$files; do show "$$f"; done
	fi
	[ -n "$$installed" ] || printf "$(C_DIM)(ambiente parado: sem informação do que está instalado)$(C_RESET)\n"

.PHONY: scaffold
scaffold: check-env  ## Cria a estrutura de um módulo novo em addons/ (MODULE=nome; IN=<pasta> para outra pasta de addons)
	@test -n "$(MODULE)" || { printf "$(C_RED)✗ uso: make scaffold MODULE=<nome_do_modulo> [IN=<pasta de addons>]$(C_RESET) $(C_DIM)(minúsculas e _, ex.: minha_app)$(C_RESET)\n"; exit 1; }
	echo "$(MODULE)" | grep -qE '^[a-z][a-z0-9_]*$$' || { printf "$(C_RED)✗ nome inválido: usa minúsculas, números e _ (ex.: minha_app)$(C_RESET)\n"; exit 1; }
	BASE="$(if $(IN),$(call addons_abs,$(IN)),$(ROOT_DIR)/addons)"
	test -d "$$BASE" || { printf "$(C_RED)✗ a pasta IN=$(IN) não existe$(C_RESET)\n"; exit 1; }
	DIR="$$BASE/$(MODULE)"
	test ! -e "$$DIR" || { printf "$(C_RED)✗ $$DIR já existe$(C_RESET)\n"; exit 1; }
	# garante a identidade no .env (acrescenta os defaults se as chaves faltarem,
	# p.ex. num .env criado por uma versão anterior do setup)
	for kv in "MODULE_AUTHOR=A Minha Empresa" "MODULE_WEBSITE=https://www.example.com" "MODULE_CONTRIBUTORS="; do
		k=$${kv%%=*}
		if ! grep -qE "^[[:space:]]*$$k[[:space:]]*=" $(ENV_FILE); then
			echo "$$kv" >> $(ENV_FILE)
			printf "$(C_YELL)! $$k acrescentado ao .env com o valor por omissão — edita-o$(C_RESET)\n"
		fi
	done
	AUTHOR="$$(sed -nE 's/^[[:space:]]*MODULE_AUTHOR[[:space:]]*=[[:space:]]*//p' $(ENV_FILE) | tail -1)"
	WEBSITE="$$(sed -nE 's/^[[:space:]]*MODULE_WEBSITE[[:space:]]*=[[:space:]]*//p' $(ENV_FILE) | tail -1)"
	CONTRIB="$$(sed -nE 's/^[[:space:]]*MODULE_CONTRIBUTORS[[:space:]]*=[[:space:]]*//p' $(ENV_FILE) | tail -1)"
	# "Ana, Rui" → 'Ana', 'Rui' (lista python no manifesto)
	if [ -n "$$CONTRIB" ]; then
		CONTRIB_PY="'$$(echo "$$CONTRIB" | sed -E "s/[[:space:]]*,[[:space:]]*/', '/g")'"
	else
		CONTRIB_PY=""
	fi
	# minha_app → "Minha App" (nome apresentável) e "MinhaApp" (classe python)
	TITLE="$$(echo "$(MODULE)" | awk -F_ '{for(i=1;i<=NF;i++){$$i=toupper(substr($$i,1,1)) substr($$i,2)}}1')"
	CLASS="$$(echo "$$TITLE" | tr -d ' ')"
	VERSION="$(ODOO_VERSION).1.0.0"
	# substitui os placeholders @X@ dos templates (bash puro — sem problemas de escaping)
	render() {
		local t="$$1"
		t="$${t//@MODULE@/$(MODULE)}"
		t="$${t//@TITLE@/$$TITLE}"
		t="$${t//@CLASS@/$$CLASS}"
		t="$${t//@AUTHOR@/$$AUTHOR}"
		t="$${t//@WEBSITE@/$$WEBSITE}"
		t="$${t//@CONTRIB@/$$CONTRIB_PY}"
		t="$${t//@VERSION@/$$VERSION}"
		printf '%s\n' "$$t"
	}
	mkdir -p "$$DIR/models" "$$DIR/views" "$$DIR/security"
	render "$$SCAFFOLD_MANIFEST" > "$$DIR/__manifest__.py"
	echo "from . import models" > "$$DIR/__init__.py"
	echo "from . import models" > "$$DIR/models/__init__.py"
	render "$$SCAFFOLD_MODELS" > "$$DIR/models/models.py"
	render "$$SCAFFOLD_VIEWS" > "$$DIR/views/views.xml"
	echo "id,name,model_id:id,group_id:id,perm_read,perm_write,perm_create,perm_unlink" > "$$DIR/security/ir.model.access.csv"
	render "$$SCAFFOLD_README" > "$$DIR/README.md"
	printf "$(C_GREEN)✓ módulo criado em $$DIR$(C_RESET)\n"
	printf "$(C_DIM)  autor: $$AUTHOR · website: $$WEBSITE · versão: $$VERSION$(C_RESET)\n"
	printf "$(C_DIM)  próximo passo: make install MODULE=$(MODULE)$(C_RESET)\n"
	# pasta nova dentro de repos/ → o addons_path muda; avisa se o servidor já corre
	if [ -n "$(IN)" ] && [ "$${DIR#$(REPOS_DIR)/}" != "$$DIR" ] && ! echo " $(REPOS_ADDONS) " | grep -q " $$BASE "; then
		printf "$(C_YELL)  nova pasta de addons em repos/ — corre make restart para o servidor a ver$(C_RESET)\n"
	fi


# ═════════════════════════════════════════════════════════════════════
# Migração de versão
#
#   make migrate DB=<bd> TO=<versão>         BD: OpenUpgrade (OCA), Community
#   make migrate-module MODULE=<m> TO=<v>    código: odoo-module-migrator (OCA)
#   make migrate-odoo DB=<bd> TO=<versão>    BD: serviço oficial (Enterprise)
#
# O Odoo Community não migra BDs entre versões majors sozinho. O OpenUpgrade
# migra UMA versão de cada vez (16→17→18): para cada passo, restaura a BD no
# ambiente da versão seguinte e corre `odoo -u all` com os scripts do
# OpenUpgrade. Os módulos custom instalados na BD TÊM de existir já migrados
# em addons/ para a versão de destino (make migrate-module) — senão o -u all
# falha ou deixa-os de fora. Módulos Enterprise não são suportados pelo
# OpenUpgrade: aí só o serviço oficial (make migrate-odoo).
# ═════════════════════════════════════════════════════════════════════
.PHONY: migrate
migrate: guard check-env  ## Migra uma BD para outra versão via OpenUpgrade (DB=<bd> TO=<versão>; SWITCH=1 activa no fim)
	@test -n "$(TO)" || { printf "$(C_RED)✗ uso: make migrate DB=<bd> TO=<versão>$(C_RESET) $(C_DIM)(ex.: TO=17.0; FROM=<versão> se não for a do .env)$(C_RESET)\n"; exit 1; }
	# cada passo restaura a BD, com o mesmo nome, no Postgres do ambiente da
	# versão seguinte; com um Postgres partilhado (DB_HOST) esse é o mesmo
	# servidor, e o restore apagaria a BD original
	if [ -n "$(DB_EXTERNAL)" ]; then
		printf "$(C_RED)✗ make migrate não funciona com um Postgres partilhado (DB_HOST=$(DB_EXTERNAL) no .env)$(C_RESET)\n"
		printf "$(C_DIM)  a migração restaura a BD com o mesmo nome no ambiente da versão seguinte, o que no mesmo servidor apagaria a original.$(C_RESET)\n"
		printf "$(C_DIM)  Faz a migração num clone com Postgres próprio (DB_HOST vazio) e depois make backup lá / make restore aqui.$(C_RESET)\n"
		exit 1
	fi
	FROM="$(if $(FROM),$(FROM),$(ODOO_VERSION))"
	DBNAME="$(DB)"
	for v in "$$FROM" "$(TO)"; do
		echo "$$v" | grep -qE '^[0-9]+\.0$$' || { printf "$(C_RED)✗ versão inválida: $$v (usa o formato 16.0, 17.0, …)$(C_RESET)\n"; exit 1; }
	done
	F=$${FROM%%.*}; T=$$(echo "$(TO)" | cut -d. -f1)
	[ "$$T" -gt "$$F" ] || { printf "$(C_RED)✗ TO ($(TO)) tem de ser superior a FROM ($$FROM) — o OpenUpgrade não faz downgrade$(C_RESET)\n"; exit 1; }
	[ "$$F" -ge 14 ] || { printf "$(C_RED)✗ este fluxo (scripts OpenUpgrade sobre o Odoo oficial) só existe a partir da 14.0$(C_RESET)\n"; exit 1; }
	command -v git >/dev/null 2>&1 || { printf "$(C_RED)✗ git não está instalado (necessário para obter o OpenUpgrade)$(C_RESET)\n"; exit 1; }
	if [ -n "$(ENTERPRISE_FOUND)" ]; then
		printf "$(C_YELL)! ambiente Enterprise: o OpenUpgrade NÃO migra módulos Enterprise — se a BD os usa, usa make migrate-odoo (serviço oficial)$(C_RESET)\n"
	fi
	PLAN="$$FROM"; c=$$F; while [ $$c -lt $$T ]; do c=$$((c+1)); PLAN="$$PLAN → $$c.0"; done
	printf "$(C_BOLD)Migração da BD $$DBNAME: $$PLAN$(C_RESET)\n"
	printf "$(C_DIM)  cada passo deixa um backup em $(BACKUP_ABS) (ponto de retorno) e um log em $(MIGRATIONS_DIR)$(C_RESET)\n\n"
	mkdir -p "$(MIGRATIONS_DIR)"
	cur=$$F
	while [ $$cur -lt $$T ]; do
		CV="$$cur.0"; NV="$$((cur+1)).0"
		printf "$(C_BOLD)━━ passo $$CV → $$NV ━━$(C_RESET)\n"
		SNAP="$${DBNAME}_antes-de-$$NV.zip"
		$(MAKE) --no-print-directory backup _V=$$CV DB=$$DBNAME BACKUP_NAME=$$SNAP
		OU="$(MIGRATIONS_DIR)/openupgrade-$$NV"
		if [ ! -d "$$OU/.git" ]; then
			printf "$(C_CYAN)→ a obter o OpenUpgrade $$NV ($(OPENUPGRADE_REPO))$(C_RESET)\n"
			git clone --depth 1 -b "$$NV" "$(OPENUPGRADE_REPO)" "$$OU"
		else
			git -C "$$OU" pull --ff-only -q 2>/dev/null || true
		fi
		$(MAKE) --no-print-directory restore _V=$$NV FILE="$(BACKUP_ABS)/$$SNAP" DB=$$DBNAME RESTORE_START=0
		$(MAKE) --no-print-directory _migrate-step _V=$$NV DB=$$DBNAME OU="$$OU" LOG="$(MIGRATIONS_DIR)/$${DBNAME}_$$CV-para-$$NV.log"
		cur=$$((cur+1))
	done
	printf "\n$(C_GREEN)✓ BD $$DBNAME migrada para o Odoo $(TO)$(C_RESET) $(C_DIM)(ambiente odoo-$$(echo $(TO) | tr . -); a BD original na $$FROM ficou intacta)$(C_RESET)\n"
	if [ "$(SWITCH)" = "1" ]; then
		$(MAKE) --no-print-directory _set-env KEY=ODOO_VERSION VAL="$(TO)"
		$(MAKE) --no-print-directory _set-env KEY=ODOO_DB VAL="$$DBNAME"
		$(MAKE) --no-print-directory up
	else
		printf "$(C_DIM)  para usar: no .env põe ODOO_VERSION=$(TO) e ODOO_DB=$$DBNAME e corre make up (ou repete com SWITCH=1)$(C_RESET)\n"
	fi

# um passo de migração: corre odoo -u all com os scripts do OpenUpgrade no
# ambiente da versão _V (a BD já foi restaurada lá pelo make migrate)
.PHONY: _migrate-step
_migrate-step: guard
	@printf "$(C_CYAN)→ odoo $(ODOO_VERSION): -u all com OpenUpgrade em $(DB) (demora; log: $(LOG))$(C_RESET)\n"
	$(DB_START)
	$(COMPOSE) run --rm -T --no-deps -v "$(OU)":/mnt/openupgrade:ro odoo \
		odoo -d "$(DB)" \
			--addons-path=/mnt/openupgrade$(ADDONS_PATH_CE) \
			--upgrade-path=/mnt/openupgrade/openupgrade_scripts/scripts \
			--load=base,web,openupgrade_framework \
			-u all --stop-after-init --log-level=warn 2>&1 | tee "$(LOG)"
	test $${PIPESTATUS[0]} -eq 0 || {
		printf "$(C_RED)✗ a migração para $(ODOO_VERSION) falhou — vê $(LOG)$(C_RESET)\n"
		printf "$(C_YELL)  causas habituais: módulo custom não migrado para $(ODOO_VERSION) (make migrate-module) ou módulo sem scripts no OpenUpgrade;$(C_RESET)\n"
		printf "$(C_YELL)  corrige e repete o make migrate — o backup anterior ao passo está em $(BACKUP_ABS)$(C_RESET)\n"
		exit 1
	}
	printf "$(C_GREEN)✓ passo concluído: $(DB) está agora na $(ODOO_VERSION)$(C_RESET)\n"

.PHONY: migrate-module
migrate-module: guard check-env  ## Migra o CÓDIGO de um módulo entre versões (MODULE=<m> TO=<v> [FROM=<v>]) — semi-automático
	@test -n "$(MODULE)" && test -n "$(TO)" || { printf "$(C_RED)✗ uso: make migrate-module MODULE=<nome> TO=<versão> [FROM=<versão>]$(C_RESET)\n"; exit 1; }
	FROM="$(if $(FROM),$(FROM),$(ODOO_VERSION))"
	# procura o módulo em todas as pastas de addons (addons/, repos/, ADDONS_PATHS)
	HOST=""; CONT=""
	for m in $(ADDONS_MAP); do
		if [ -d "$${m%%=*}/$(MODULE)" ]; then HOST="$${m%%=*}"; CONT="$${m#*=}"; break; fi
	done
	test -n "$$HOST" || { printf "$(C_RED)✗ módulo $(MODULE) não encontrado em nenhuma pasta de addons$(C_RESET) $(C_DIM)(make status lista-as)$(C_RESET)\n"; exit 1; }
	$(MAKE) --no-print-directory ensure-image
	mkdir -p "$(MIGRATIONS_DIR)"
	LOG="$(MIGRATIONS_DIR)/$(MODULE)_$$FROM-para-$(TO).log"
	printf "$(C_CYAN)→ odoo-module-migrator: $(MODULE) $$FROM → $(TO) (altera $$HOST/$(MODULE) no lugar; log: $$LOG)$(C_RESET)\n"
	printf "$(C_DIM)  faz commit/backup do módulo antes — a ferramenta trata da parte mecânica, o resto é manual$(C_RESET)\n"
	$(COMPOSE) run --rm -T --no-deps --user root odoo bash -c '\
		pip3 install -q odoo-module-migrator \
		&& odoo-module-migrate --directory '"$$CONT"' --modules $(MODULE) \
			--init-version-name '"$$FROM"' --target-version-name $(TO) --no-commit; \
		rc=$$?; chown -R $$(id -u):$$(id -g) '"$$CONT"'/$(MODULE); exit $$rc' 2>&1 | tee "$$LOG"
	test $${PIPESTATUS[0]} -eq 0 || { printf "$(C_RED)✗ o migrador falhou — vê $$LOG$(C_RESET)\n"; exit 1; }
	N=$$(grep -ciE 'warning|todo|manual' "$$LOG" 2>/dev/null || true)
	printf "$(C_GREEN)✓ parte mecânica feita em $$HOST/$(MODULE)$(C_RESET) $(C_DIM)($$N aviso(s) no log a rever à mão)$(C_RESET)\n"
	printf "$(C_YELL)  revê o diff e o log; testa com: ODOO_VERSION=$(TO) no .env → make up → make install MODULE=$(MODULE)$(C_RESET)\n"

.PHONY: migrate-odoo
migrate-odoo: guard check-env  ## Upgrade da BD pelo serviço oficial upgrade.odoo.com (Enterprise; DB=<bd> TO=<v> MODE=test|production)
	@test -n "$(TO)" || { printf "$(C_RED)✗ uso: make migrate-odoo DB=<bd> TO=<versão> [MODE=test|production]$(C_RESET)\n"; exit 1; }
	$(MAKE) --no-print-directory ensure-image
	printf "$(C_CYAN)→ serviço oficial de upgrade (upgrade.odoo.com), modo $(MODE): $(DB) → $(TO)$(C_RESET)\n"
	printf "$(C_DIM)  requer subscrição Enterprise válida; a BD é enviada para a Odoo — segue as mensagens do script$(C_RESET)\n"
	$(DB_START)
	$(COMPOSE) run --rm --no-deps \
		-e PGHOST=$(DB_HOST_EFF) -e PGPORT=$(DB_PORT_EFF) -e PGUSER=$(PGUSER) -e PGPASSWORD="$(call env,POSTGRES_PASSWORD)" \
		odoo bash -c 'python3 <(curl -sS https://upgrade.odoo.com/upgrade) $(MODE) -d "$(DB)" -t $(TO)'
	printf "$(C_DIM)  a BD actualizada fica neste Postgres (ambiente $(ODOO_VERSION)); para a usar na $(TO): make backup DB=<nome-devolvido>, depois no .env ODOO_VERSION=$(TO) → make restore FILE=…$(C_RESET)\n"

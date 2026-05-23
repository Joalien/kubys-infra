REMOTE_HOST   = kubys.fr
REMOTE_USER   = gateway
REMOTE_DIR    = /home/gateway/gateway
SETUP_USER   ?= $(shell whoami)
# Cert wildcard *.kubys.fr (+ apex kubys.fr) → un seul cert couvre tous les
# sous-domaines actuels et futurs. Override possible : make cert DOMAIN=autre.tld
DOMAIN       ?= kubys.fr

setup:
	# Crée le user `gateway` + Docker + SSH keys sur le Pi. Idempotent.
	# Lancé via SETUP_USER (sudoer existant), pas via REMOTE_USER (= gateway,
	# qui n'existe pas encore avant cette étape).
	scp setup.sh $(SETUP_USER)@$(REMOTE_HOST):/tmp/setup-gateway.sh
	ssh -t $(SETUP_USER)@$(REMOTE_HOST) "bash /tmp/setup-gateway.sh && rm /tmp/setup-gateway.sh"

cert:
	# Lancé via SETUP_USER (sudoer existant), pas REMOTE_USER (= gateway, non-sudoer
	# par design). setup-cert.sh fait sudo apt-get install + écrit /opt/certbot-venv
	# + /etc/letsencrypt + /etc/systemd/system/, c'est root-only.
	# -t : alloue un TTY pour le prompt sudo.
	scp setup-cert.sh $(SETUP_USER)@$(REMOTE_HOST):/tmp/setup-cert.sh
	ssh -t $(SETUP_USER)@$(REMOTE_HOST) "bash /tmp/setup-cert.sh $(DOMAIN) && rm /tmp/setup-cert.sh"

deploy:
	scp docker-compose.yml nginx.conf $(REMOTE_USER)@$(REMOTE_HOST):$(REMOTE_DIR)/
	ssh $(REMOTE_USER)@$(REMOTE_HOST) "cd $(REMOTE_DIR) && docker compose up -d"
	ssh $(REMOTE_USER)@$(REMOTE_HOST) "docker exec gateway nginx -t && docker exec gateway nginx -s reload"

logs:
	ssh $(REMOTE_USER)@$(REMOTE_HOST) "cd $(REMOTE_DIR) && docker compose logs -f"

status:
	ssh $(REMOTE_USER)@$(REMOTE_HOST) "cd $(REMOTE_DIR) && docker compose ps"

stop:
	ssh $(REMOTE_USER)@$(REMOTE_HOST) "cd $(REMOTE_DIR) && docker compose down"

restart:
	ssh $(REMOTE_USER)@$(REMOTE_HOST) "cd $(REMOTE_DIR) && docker compose restart"

.PHONY: setup cert deploy logs status stop restart

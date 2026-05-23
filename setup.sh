#!/usr/bin/env bash
# Bootstrap idempotent du user `gateway` sur le Pi (Debian/Raspberry Pi OS).
# À lancer comme un utilisateur sudoer sur l'host via `make setup`.
#
# Étapes (toutes idempotentes) :
#   1. Crée le user `gateway` s'il n'existe pas.
#   2. Recopie les authorized_keys du sudoer courant → permet SSH en gateway@host.
#   3. Installe Docker si absent.
#   4. Ajoute gateway au groupe docker.
#   5. Active Docker au boot.
#   6. Crée /home/gateway/gateway/ pour les fichiers du compose.
set -euo pipefail

GATEWAY_USER="gateway"
GATEWAY_DIR="/home/${GATEWAY_USER}/gateway"

echo "=== Gateway setup ==="

# --- 1. User gateway ---
if id "${GATEWAY_USER}" &>/dev/null; then
    echo "[ok] user ${GATEWAY_USER} already exists"
else
    echo "[..] creating user ${GATEWAY_USER}"
    sudo useradd -m -s /bin/bash "${GATEWAY_USER}"
    echo "[ok] user ${GATEWAY_USER} created"
fi

# --- 2. SSH authorized_keys (recopie depuis le sudoer courant) ---
CURRENT_KEYS="${HOME}/.ssh/authorized_keys"
GATEWAY_SSH="/home/${GATEWAY_USER}/.ssh"
GATEWAY_KEYS="${GATEWAY_SSH}/authorized_keys"

if [ -f "${CURRENT_KEYS}" ]; then
    sudo mkdir -p "${GATEWAY_SSH}"
    sudo cp "${CURRENT_KEYS}" "${GATEWAY_KEYS}"
    sudo chown -R "${GATEWAY_USER}:${GATEWAY_USER}" "${GATEWAY_SSH}"
    sudo chmod 700 "${GATEWAY_SSH}"
    sudo chmod 600 "${GATEWAY_KEYS}"
    echo "[ok] authorized_keys copied to ${GATEWAY_USER}"
else
    echo "[!!] no ${CURRENT_KEYS} found - configure SSH access to ${GATEWAY_USER} manually"
fi

# --- 3. Docker ---
if command -v docker &>/dev/null; then
    echo "[ok] Docker already installed: $(docker --version)"
else
    echo "[..] installing Docker"
    curl -fsSL https://get.docker.com | sudo sh
    echo "[ok] Docker installed"
fi

# --- 4. Group docker ---
if groups "${GATEWAY_USER}" | grep -q '\bdocker\b'; then
    echo "[ok] ${GATEWAY_USER} already in docker group"
else
    echo "[..] adding ${GATEWAY_USER} to docker group"
    sudo usermod -aG docker "${GATEWAY_USER}"
    echo "[ok] ${GATEWAY_USER} added to docker group"
fi

# --- 5. Docker au boot ---
sudo systemctl enable docker >/dev/null 2>&1 || true
echo "[ok] Docker enabled on boot"

# --- 6. Deploy dir ---
if [ -d "${GATEWAY_DIR}" ]; then
    echo "[ok] ${GATEWAY_DIR} exists"
else
    sudo -u "${GATEWAY_USER}" mkdir -p "${GATEWAY_DIR}"
    echo "[ok] ${GATEWAY_DIR} created"
fi

# --- Warning : ports 80/443 déjà pris ? ---
if sudo ss -tlnp 2>/dev/null | grep -E ':(80|443)\b' | grep -v 'gateway' >/dev/null; then
    echo ""
    echo "[!!] Quelque chose écoute déjà sur :80 ou :443 sous un autre nom :"
    sudo ss -tlnp 2>/dev/null | grep -E ':(80|443)\b' | sed 's/^/     /'
    echo "     → arrête le container ou process concurrent avant make deploy"
fi

echo ""
echo "=== Setup complete ==="
echo "Next steps depuis ta machine (ordre important — nginx.conf référence les"
echo "cert paths en dur, donc deploy avant cert = container en restart loop) :"
echo "  make cert     # bootstrap Let's Encrypt + Infomaniak (cf. README)"
echo "  make deploy   # push compose + nginx.conf, démarre le container gateway"

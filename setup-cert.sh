#!/usr/bin/env bash
# Setup idempotent du cert Let's Encrypt wildcard *.kubys.fr (+ apex kubys.fr).
# Lancé sur le Pi via `make cert` (ssh -t pour le prompt sudo).
#
# Étapes :
#   1. Installe certbot + plugin dns-infomaniak dans /opt/certbot-venv (one-time).
#   2. Vérifie /etc/letsencrypt/infomaniak.ini (token API à créer manuellement).
#   3. certbot certonly --dns-infomaniak -d kubys.fr -d *.kubys.fr (idempotent).
#   4. Installe le deploy hook qui reload nginx après chaque renouvellement.
#   5. Active un systemd timer qui tourne `certbot renew` deux fois par jour.
#
# Token Infomaniak : https://manager.infomaniak.com/v3/<account>/api/tokens
#                    scope = "Domain" (lecture + écriture DNS).
set -euo pipefail

DOMAIN="${1:-kubys.fr}"
WILDCARD="*.${DOMAIN}"
CREDS_FILE="/etc/letsencrypt/infomaniak.ini"
VENV_DIR="/opt/certbot-venv"
CERTBOT_BIN="$VENV_DIR/bin/certbot"
SYMLINK="/usr/local/bin/certbot"

echo "[cert] domain=$DOMAIN wildcard=$WILDCARD"

# --- 1. Install certbot + plugin via venv ---
if [ ! -x "$CERTBOT_BIN" ]; then
    echo "[cert] installing certbot + certbot-dns-infomaniak (venv)"
    sudo apt-get update
    sudo apt-get install -y python3 python3-venv python3-pip
    sudo python3 -m venv "$VENV_DIR"
    sudo "$VENV_DIR/bin/pip" install --upgrade pip
    sudo "$VENV_DIR/bin/pip" install certbot certbot-dns-infomaniak
    sudo ln -sf "$CERTBOT_BIN" "$SYMLINK"
    echo "[cert] certbot installé : $($CERTBOT_BIN --version)"
else
    echo "[cert] certbot déjà installé : $($CERTBOT_BIN --version)"
fi

# --- 2. Vérification des credentials Infomaniak ---
if ! sudo test -f "$CREDS_FILE"; then
    cat <<EOF >&2

[cert] $CREDS_FILE absent.

Crée-le sur le Pi UNE FOIS avec ton token API Infomaniak :

  sudo mkdir -p /etc/letsencrypt
  echo 'dns_infomaniak_token = TON_TOKEN_ICI' | sudo tee $CREDS_FILE
  sudo chmod 600 $CREDS_FILE
  sudo chown root:root $CREDS_FILE

Génère le token : https://manager.infomaniak.com/v3/<account>/api/tokens
  scope nécessaire : "Domain" (lecture + écriture DNS)

Puis relance : make cert
EOF
    exit 1
fi
sudo chmod 600 "$CREDS_FILE"
echo "[cert] creds OK ($CREDS_FILE)"

# --- 3. Request / renew cert ---
# --keep-until-expiring : certbot ne re-renouvelle pas si pas encore besoin.
# --expand : si on ajoute des SANs au cert existant, étend au lieu de créer un nouveau lineage.
echo "[cert] certbot certonly..."
sudo "$SYMLINK" certonly \
    --authenticator dns-infomaniak \
    --dns-infomaniak-credentials "$CREDS_FILE" \
    --dns-infomaniak-propagation-seconds 60 \
    --non-interactive --agree-tos --no-eff-email \
    --email "${LETSENCRYPT_EMAIL:-josquin.cornec+letsencrypt@kubys.fr}" \
    --keep-until-expiring \
    --expand \
    --cert-name "$DOMAIN" \
    -d "$DOMAIN" \
    -d "$WILDCARD"

# --- 4. Deploy hook (reload nginx après chaque renouvellement) ---
HOOK_DIR="/etc/letsencrypt/renewal-hooks/deploy"
HOOK_FILE="$HOOK_DIR/reload-gateway.sh"
sudo mkdir -p "$HOOK_DIR"
sudo tee "$HOOK_FILE" >/dev/null <<'EOF'
#!/bin/sh
# Re-charge la config nginx de la gateway après chaque renouvellement réussi.
# Géré par certbot via /etc/letsencrypt/renewal-hooks/deploy/.
docker exec gateway nginx -s reload 2>/dev/null || true
EOF
sudo chmod +x "$HOOK_FILE"
echo "[cert] deploy hook installé : $HOOK_FILE"

# --- 5. Systemd timer auto-renew (twice daily, randomized) ---
SERVICE=/etc/systemd/system/certbot-renew.service
TIMER=/etc/systemd/system/certbot-renew.timer

if [ ! -f "$SERVICE" ] || [ ! -f "$TIMER" ]; then
    echo "[cert] installing systemd timer certbot-renew"
    sudo tee "$SERVICE" >/dev/null <<EOF
[Unit]
Description=Renew Let's Encrypt certs
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=$SYMLINK renew --quiet
EOF
    sudo tee "$TIMER" >/dev/null <<'EOF'
[Unit]
Description=Twice-daily Let's Encrypt renew

[Timer]
OnCalendar=*-*-* 02,14:00:00
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
EOF
    sudo systemctl daemon-reload
fi
sudo systemctl enable --now certbot-renew.timer >/dev/null
echo "[cert] timer actif : $(sudo systemctl is-active certbot-renew.timer)"

# --- Récap ---
echo ""
echo "=== Cert prêt ==="
echo "  fullchain : /etc/letsencrypt/live/$DOMAIN/fullchain.pem"
echo "  privkey   : /etc/letsencrypt/live/$DOMAIN/privkey.pem"
sudo openssl x509 -enddate -noout -in "/etc/letsencrypt/live/$DOMAIN/cert.pem" | sed 's/^/  /'
sudo openssl x509 -text -noout -in "/etc/letsencrypt/live/$DOMAIN/cert.pem" \
    | grep -A1 "Subject Alternative Name" | tail -1 | sed 's/^/  SAN: /'
echo ""
echo "Renouvellement auto : systemctl status certbot-renew.timer"
echo "Test dry-run         : sudo $SYMLINK renew --dry-run"

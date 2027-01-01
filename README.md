# kubys-infra — gateway

Reverse proxy nginx mutualisé pour les apps sur le Raspberry Pi `kubys.fr`.
Point d'entrée unique sur `:80` (redirect HTTPS) et `:443` (TLS terminé ici),
routage par `Host` header. Cert wildcard `*.kubys.fr` + apex via Let's Encrypt
(DNS-01 Infomaniak), renouvellement automatique.

## Architecture

```
              Internet
                 │
        ┌────────┼────────┐
        ▼ :80    ▼ :443
     ┌───────────────────┐
     │   nginx gateway   │   TLS terminé ici
     │   (nginx:alpine)  │
     └─────────┬─────────┘
               │  HTTP loopback Docker (host.docker.internal:<port>)
               ▼
       kubys.fr          → :8080
       staging.kubys.fr  → :8081
       gpl.kubys.fr      → :8082
       leek.kubys.fr     → :8083
```

## Routes

| Domaine | Backend |
|---|---|
| `kubys.fr` | `localhost:8080` |
| `staging.kubys.fr` | `localhost:8081` |
| `gpl.kubys.fr` | `localhost:8082` |
| `leek.kubys.fr` | `localhost:8083` |

HTTP redirigé en 301 vers HTTPS pour les 4.

## Fichiers

```
Makefile             # setup / cert / deploy / logs / status / stop / restart
docker-compose.yml   # service gateway (nginx:alpine, ports 80+443)
nginx.conf           # server blocks, monté sur /etc/nginx/conf.d/default.conf
setup.sh             # bootstrap idempotent du user gateway sur le Pi
setup-cert.sh        # bootstrap idempotent Let's Encrypt + Infomaniak
```

## Cibles Make

| Cible | Effet |
|---|---|
| `make setup` | Crée le user `gateway` sur le Pi + Docker + SSH keys. |
| `make cert` | Install certbot venv + plugin Infomaniak, request/renew cert, installe systemd timer. Idempotent. |
| `make deploy` | scp + `compose up -d` + `nginx -t && nginx -s reload`. Le `-t` skip le reload si la conf est invalide. |
| `make logs` / `status` / `stop` / `restart` | Wrappers `docker compose`. |

## Bootstrap initial

```bash
# 1. Token API Infomaniak (scope "Domain") :
#    https://manager.infomaniak.com/v3/<account>/api/tokens
# Depuis un compte sudoer sur le Pi (gateway n'a pas sudo) :
sudo mkdir -p /etc/letsencrypt
echo 'dns_infomaniak_token = TON_TOKEN' | sudo tee /etc/letsencrypt/infomaniak.ini
sudo chmod 600 /etc/letsencrypt/infomaniak.ini

# 2. Bootstrap (ordre important — nginx.conf référence les certs en dur,
#    deploy avant cert = restart loop) :
make setup
make cert
make deploy
```

## Renouvellement

Le `certbot-renew.timer` (systemd, installé par `make cert`) tourne 2× par jour,
renouvelle si <30j, et déclenche le deploy hook `nginx -s reload` sur succès.
Rien à faire.

Pour debug, depuis un compte sudoer sur le Pi :

```bash
systemctl list-timers certbot-renew.timer
sudo certbot renew --dry-run                  # valide la chaîne
sudo certbot renew --force-renewal            # ⚠ rate limit 5/semaine
```

## Ajouter un domaine

- **Sous-domaine de `kubys.fr`** : rien à faire côté cert (wildcard), ajoute un
  `server` block dans `nginx.conf` puis `make deploy`.
- **Domaine racine différent** : ajoute `-d autre.tld -d "*.autre.tld"` dans
  `setup-cert.sh`, puis `make cert && make deploy` (`--expand` étend le cert).


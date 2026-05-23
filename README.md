# kubys-infra — gateway

Reverse proxy nginx mutualisé pour les apps qui tournent sur le Raspberry Pi 5
(`kubys.fr`). Point d'entrée unique sur `:80` (HTTP, redirect vers HTTPS) et
`:443` (HTTPS terminé ici), routage par `Host` header. Cert wildcard
`*.kubys.fr` + apex `kubys.fr` géré par Let's Encrypt via le DNS-01 challenge
chez Infomaniak, renouvellement automatique.

## Architecture

```
                                Internet
                                   │
                  ┌────────────────┼────────────────┐
                  ▼                                 ▼
            ┌──────────┐                      ┌──────────┐
            │   :80    │                      │   :443   │
            │  HTTP    │                      │  HTTPS   │
            └─────┬────┘                      └─────┬────┘
                  │                                 │ (TLS terminé ici,
                  │ 301                             │  cert wildcard
                  └────────────────┬────────────────┘  Let's Encrypt)
                                   ▼
                  ┌─────────────────────────────────────────────┐
                  │       nginx:alpine (gateway)           │
                  │       ./nginx.conf monté                    │
                  │       /etc/letsencrypt monté en ro          │
                  │                                             │
                  │  match $http_host :                         │
                  │    kubys.fr           ──► :8080             │
                  │    staging.kubys.fr   ──► :8081             │
                  │    gpl.kubys.fr       ──► :8082             │
                  └─────────────────────┬───────────────────────┘
                                        │
                                        │  HTTP en clair (loopback Docker)
                                        │  host.docker.internal:<port>
                                        ▼
                  ┌─────────────────────────────────────────────┐
                  │     Apps (containers Docker, indépendants)  │
                  │     chacune expose 1 port sur localhost     │
                  └─────────────────────────────────────────────┘

         ───────────  Côté host (Pi), géré par certbot venv  ───────────
                  ┌─────────────────────────────────────────────┐
                  │  /opt/certbot-venv (certbot + plugin DNS    │
                  │   Infomaniak)                               │
                  │  /etc/letsencrypt/live/kubys.fr/{fullchain, │
                  │   privkey}.pem                              │
                  │  certbot-renew.timer (systemd, 2×/jour)     │
                  │  deploy hook : nginx -s reload après renew  │
                  └─────────────────────────────────────────────┘
```

Le trafic est chiffré entre le browser et la gateway (TLS termination at the
edge). Entre la gateway et les apps, c'est du HTTP nu sur la loopback Docker du
Pi — jamais sur le réseau public.

## Routes actuelles

| Domaine | Backend | TLS |
|---|---|---|
| `kubys.fr` | `localhost:8080` | ✓ (wildcard) |
| `staging.kubys.fr` | `localhost:8081` | ✓ (wildcard) |
| `gpl.kubys.fr` | `localhost:8082` | ✓ (wildcard) |

Toutes les requêtes HTTP sont redirigées en 301 vers HTTPS.

## Fichiers

```
.
├── README.md            # Ce fichier
├── Makefile             # setup / cert / deploy / logs / status / stop / restart
├── docker-compose.yml   # service gateway (nginx:alpine, ports 80+443)
├── nginx.conf           # server blocks (monté sur /etc/nginx/conf.d/default.conf)
├── setup.sh             # bootstrap idempotent du user gateway sur le Pi
└── setup-cert.sh        # bootstrap idempotent Let's Encrypt + Infomaniak
```

## Workflow

### Modifier une route ou ajouter un domaine

1. Édite `nginx.conf` : nouveau `server` block ou modif d'un existant.
2. Si nouveau sous-domaine de `kubys.fr` : il est **déjà couvert** par le
   wildcard, rien à faire côté cert.
3. Si nouveau domaine racine (pas `*.kubys.fr`) : ajouter `-d nouveau.tld` dans
   `setup-cert.sh` et re-`make cert`.
4. `make deploy` — scp + `docker compose up -d` + `nginx -t && nginx -s reload`.

Le `nginx -t` valide la config avant le reload : une typo n'écrase pas la prod,
le reload est skippé et la config en mémoire reste.

### Cibles Make

| Cible | Effet |
|---|---|
| `make setup` | Crée le user `gateway` sur le Pi + Docker + SSH keys. SSH en tant que `$(whoami)` (sudoer existant) via `SETUP_USER`. Idempotent. |
| `make cert` | Bootstrap (one-time) + renouvellement manuel. Idempotent. |
| `make deploy` | scp `docker-compose.yml` + `nginx.conf` + `compose up -d` + reload nginx |
| `make logs` | Tail des logs du container gateway |
| `make status` | `docker compose ps` |
| `make stop` | `docker compose down` |
| `make restart` | `docker compose restart` |

## Certificat TLS

Cert wildcard `*.kubys.fr` + apex `kubys.fr` (un seul cert, deux SANs) géré
par Let's Encrypt via le plugin DNS-01 Infomaniak. Renouvellement automatique
2× par jour via systemd timer, reload nginx via deploy hook.

### Comment ça marche

1. **Le cert** vit côté Pi dans `/etc/letsencrypt/live/kubys.fr/{fullchain,privkey}.pem`.
   Le container nginx le monte en read-only via `/etc/letsencrypt:/etc/letsencrypt:ro`.
2. **Le timer** `certbot-renew.timer` (systemd, installé par `setup-cert.sh`)
   tourne à 02:00 et 14:00 chaque jour avec randomized delay ±1h.
3. **`certbot renew`** vérifie chaque cert : si >30 jours restants, no-op. Sinon
   il lance le DNS-01 challenge — le plugin Infomaniak crée un record TXT
   `_acme-challenge.kubys.fr`, attend 60s de propagation, valide, supprime le TXT.
4. **Sur succès**, le deploy hook `/etc/letsencrypt/renewal-hooks/deploy/reload-gateway.sh`
   exécute `docker exec gateway nginx -s reload`. nginx ré-ouvre les fichiers
   cert sans interrompre les connexions.

### Génération initiale (une fois)

**Étape 1 — Créer un token API Infomaniak**

- URL : https://manager.infomaniak.com/v3/&lt;account&gt;/api/tokens
- Scope : **Domain** (lecture + écriture DNS)
- Le token n'est affiché qu'une fois — copie-le tout de suite

**Étape 2 — Déposer le token sur le Pi** (une fois) :

```bash
ssh gateway@kubys.fr "sudo mkdir -p /etc/letsencrypt && \
  echo 'dns_infomaniak_token = TON_TOKEN' | sudo tee /etc/letsencrypt/infomaniak.ini && \
  sudo chmod 600 /etc/letsencrypt/infomaniak.ini && \
  sudo chown root:root /etc/letsencrypt/infomaniak.ini"
```

**Étape 3 — Bootstrap** depuis `kubys-infra/` sur ta machine :

```bash
make setup    # crée le user gateway + Docker + SSH keys (SSH en sudoer existant)
              # → override le user via : make setup SETUP_USER=ton-sudoer
make cert     # ~30s : install certbot venv + DNS-01 challenge + systemd timer
              # (lancé via SETUP_USER aussi, car install root)
make deploy   # gateway up, nginx démarre avec le cert maintenant dispo
```

Ordre important : **cert AVANT deploy**. nginx.conf référence les cert paths
en dur, donc démarrer le container avant que les certs n'existent → nginx
plante au boot → restart loop.

`make cert` est idempotent (skip l'install et le cert si déjà OK), donc safe à
relancer.

### Renouvellement automatique

**Rien à faire** dans le cas normal — le timer fait le boulot. Pour vérifier :

```bash
# Le timer est actif ?
ssh gateway@kubys.fr "systemctl status certbot-renew.timer"

# Quand se déclenche-t-il la prochaine fois ?
ssh gateway@kubys.fr "systemctl list-timers certbot-renew.timer"

# Logs du dernier renew
ssh gateway@kubys.fr "sudo journalctl -u certbot-renew.service -n 50"
```

### Renouvellement manuel

```bash
# Dry-run : valide la chaîne complète sans rien écrire (recommandé pour debug)
ssh gateway@kubys.fr "sudo certbot renew --dry-run"

# Force le renew même si pas expiré
# ⚠ Let's Encrypt limite à 5 renewals/semaine par cert — n'en abuse pas en debug
ssh gateway@kubys.fr "sudo certbot renew --force-renewal"

# Déclenche le service systemd (= renew + deploy hook)
ssh gateway@kubys.fr "sudo systemctl start certbot-renew.service"
```

### Ajouter un nouveau domaine au cert

**Sous-domaine de `kubys.fr`** (ex. `nouveau.kubys.fr`) → **rien à faire** côté
cert, le wildcard le couvre déjà. Édite juste `nginx.conf` (nouveau `server`
block) puis `make deploy`.

**Domaine racine différent** (ex. `autre.tld`) :

1. Édite `setup-cert.sh`, ajoute `-d autre.tld -d "*.autre.tld"` à la commande
   `certbot certonly` (et un nouveau token Infomaniak si autre compte).
2. `make cert` — l'option `--expand` étend le cert existant aux nouveaux SANs
   au lieu de créer un lineage séparé.
3. `make deploy` — reload nginx.

### Vérifications

```bash
# Date d'expiration
ssh gateway@kubys.fr "sudo openssl x509 -enddate -noout -in /etc/letsencrypt/live/kubys.fr/cert.pem"

# SANs couverts
ssh gateway@kubys.fr "sudo openssl x509 -text -noout -in /etc/letsencrypt/live/kubys.fr/cert.pem \
  | grep -A1 'Subject Alternative Name'"

# Le cert servi par nginx correspond bien
curl -sI https://gpl.kubys.fr/ | head -5

# Inspection détaillée du cert servi
openssl s_client -connect gpl.kubys.fr:443 -servername gpl.kubys.fr </dev/null 2>&1 \
  | grep -E "subject|issuer|verify return"
```

## Pourquoi cette archi

- **Un seul nginx en frontal** plutôt qu'un nginx par app : un seul port 80/443
  exposé, simplifie la gestion des certs et le firewall.
- **TLS au edge** : les apps backend restent en HTTP sans cert ni rotation à
  gérer.
- **Wildcard `*.kubys.fr`** : un seul cert couvre tous les sous-domaines actuels
  et futurs (`gpl.`, `staging.`, et n'importe quel `nouveau.kubys.fr` à venir).
- **DNS-01 challenge** : nécessaire pour les wildcards (HTTP-01 ne marche pas
  car pas de sous-domaine spécifique à valider).
- **Routage par `Host`** : DNS wildcard ou enregistrements A séparés pointent
  vers la même IP, nginx tranche par le header `Host`.
- **`host.docker.internal:host-gateway`** : la gateway parle aux autres
  containers via les ports exposés sur l'host, pas via un réseau Docker
  partagé. Permet aux apps d'avoir leur propre lifecycle compose indépendant.

## Dépannage

| Symptôme | Cause probable | Fix |
|---|---|---|
| `make cert` → `infomaniak.ini absent` | Token pas encore déposé sur le Pi | [Cert §Étape 2](#génération-initiale-une-fois) |
| `make cert` → certbot `DNS problem` / `SERVFAIL` | Token sans scope DNS, ou propagation lente | Vérifie scope **Domain** sur le token Infomaniak ; augmente `--dns-infomaniak-propagation-seconds` (60 → 120) dans `setup-cert.sh` |
| `certbot renew` réussit mais nginx sert un vieux cert | Deploy hook absent ou non-exécutable | `ssh gateway@kubys.fr "sudo ls -la /etc/letsencrypt/renewal-hooks/deploy/"` doit lister `reload-gateway.sh` en `x`. À la limite : `make deploy` (reload manuel). |
| Cert proche expiration mais le timer ne renouvelle pas | Timer désactivé | `ssh gateway@kubys.fr "sudo systemctl enable --now certbot-renew.timer"` |
| `nginx -t` plante après édition de `nginx.conf` | Typo / cert path invalide | Le reload est skippé automatiquement (config en mémoire reste). `make logs` pour le détail. |
| Mixed-content WS bloqué dans le browser | Le bridge tape `ws://` au lieu de `wss://` | Bump le bootstrap TM et vérifie `BACKENDS.remote.ws` (côté repo `gpl`) |

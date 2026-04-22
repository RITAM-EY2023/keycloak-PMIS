# PMIS Keycloak

Keycloak 26.x + PostgreSQL + Nginx reverse proxy, ready for server deployment.

## Project Structure

```
pmis-keycloak/
├── deploy.sh                      ← run this to deploy
├── nginx/
│   └── nginx.conf                 ← gzip + caching config
└── keycloak/
    ├── .env                       ← your settings (edit SERVER_IP here)
    ├── sample.env                 ← reference copy
    ├── Dockerfile
    ├── docker-compose.yml
    └── imports/
        └── sample-realm.json      ← optional realm import
```

## Quick Deploy

```bash
# 1. Edit your server IP if needed
nano keycloak/.env

# 2. Run deploy
chmod +x deploy.sh
./deploy.sh
```

Then open: **http://10.1.131.199** in your browser.

## Environment Variables

| Variable | Default | Purpose |
|---|---|---|
| `SERVER_IP` | `10.1.131.199` | Server LAN/public IP |
| `KEYCLOAK_VERSION` | `26.0.7` | Keycloak image tag |
| `KEYCLOAK_HTTP_PORT` | `8080` | Host port (also on port 80) |
| `KEYCLOAK_DB_PORT` | `5431` | PostgreSQL host port |
| `KEYCLOAK_DB_NAME` | `keycloak` | Database name |
| `KEYCLOAK_DB_USER` | `keycloak` | Database user |
| `KEYCLOAK_DB_PASSWORD` | `changeme` | Database password |
| `KEYCLOAK_ADMIN_USER` | `admin` | Bootstrap admin username |
| `KEYCLOAK_ADMIN_PASSWORD` | `changeme` | Bootstrap admin password |
| `KEYCLOAK_START_MODE` | `start-dev` | `start-dev` or `start` |

## Useful Commands

```bash
# View logs
docker logs -f keycloak

# Stop stack (keep database)
docker compose -f keycloak/docker-compose.yml down

# Stop + wipe database volume
docker compose -f keycloak/docker-compose.yml down -v

# Restart just Keycloak
docker restart keycloak
```

## What's Fixed vs the Original

| Issue | Fix |
|---|---|
| Keycloak redirected to `localhost` in browser | `KC_HOSTNAME` set to server IP |
| Keycloak started before DB was ready | `depends_on` with `service_healthy` |
| `KC_PROXY=edge` deprecated in KC 26.x | Replaced with `KC_PROXY_HEADERS=xforwarded` |
| No healthcheck (no curl in image) | Bash TCP socket check |
| Slow page load on VPN (320ms × 40 requests) | Nginx gzip + asset caching |
| JVM memory unbounded | `JAVA_OPTS_APPEND` with heap limits |
| Redundant `ENTRYPOINT` in Dockerfile | Removed |

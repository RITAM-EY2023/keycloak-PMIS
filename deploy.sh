#!/usr/bin/env bash
# =============================================================================
#  deploy.sh — PMIS Keycloak
#
#  Features:
#    ✅ Builds & pushes image to DockerHub with auto-versioning (v1, v2, ...)
#    ✅ Safe re-runs — database volume is NEVER deleted
#    ✅ Only Keycloak + Nginx are restarted on redeploy (DB keeps running)
#    ✅ Health check runs inside container (port 8080 not exposed to host)
#
#  Run from project root (folder containing keycloak/ and nginx/)
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KEYCLOAK_DIR="${SCRIPT_DIR}/keycloak"
COMPOSE_FILE="${KEYCLOAK_DIR}/docker-compose.yml"
ENV_FILE="${KEYCLOAK_DIR}/.env"
VERSION_FILE="${SCRIPT_DIR}/version.txt"

# ── Colour helpers ─────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'
info()    { echo -e "${CYAN}[INFO]${RESET}  $*"; }
success() { echo -e "${GREEN}[OK]${RESET}    $*"; }
warn()    { echo -e "${YELLOW}[WARN]${RESET}  $*"; }
error()   { echo -e "${RED}[ERROR]${RESET} $*" >&2; exit 1; }
section() {
  echo ""
  echo -e "${BOLD}══════════════════════════════════════════${RESET}"
  echo -e "${BOLD}  $*${RESET}"
  echo -e "${BOLD}══════════════════════════════════════════${RESET}"
}

# ── Pre-flight ─────────────────────────────────────────────────────────────────
section "Pre-flight checks"

command -v docker >/dev/null 2>&1      || error "docker not found."
docker compose version >/dev/null 2>&1 || error "docker compose plugin not found."
[[ -f "$ENV_FILE" ]]                   || error ".env not found at $ENV_FILE"
[[ -f "$COMPOSE_FILE" ]]               || error "docker-compose.yml not found at $COMPOSE_FILE"

success "Docker OK"

# ── Load .env safely ───────────────────────────────────────────────────────────
info "Loading $ENV_FILE"
while IFS='=' read -r key value; do
  [[ -z "$key" || "$key" =~ ^# ]] && continue
  value="${value%%#*}"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  [[ -n "$key" ]] && export "$key=$value"
done < "$ENV_FILE"

SERVER_IP="${SERVER_IP:-10.1.131.199}"
KEYCLOAK_HTTP_PORT="${KEYCLOAK_HTTP_PORT:-8080}"
KEYCLOAK_ADMIN_USER="${KEYCLOAK_ADMIN_USER:-admin}"
KEYCLOAK_ADMIN_PASSWORD="${KEYCLOAK_ADMIN_PASSWORD:-changeme}"
DOCKERHUB_USERNAME="${DOCKERHUB_USERNAME:-}"
KEYCLOAK_VERSION="${KEYCLOAK_VERSION:-26.0.7}"

[[ -n "$DOCKERHUB_USERNAME" ]] || error "DOCKERHUB_USERNAME is not set in .env"

success "Environment loaded"
info "Server IP : $SERVER_IP"
info "DockerHub : $DOCKERHUB_USERNAME"

# ── Version management ─────────────────────────────────────────────────────────
section "Version management"

if [[ ! -f "$VERSION_FILE" ]]; then
  echo "0" > "$VERSION_FILE"
  info "Created version.txt (starting at v1)"
fi

CURRENT_VERSION="$(cat "$VERSION_FILE")"
NEXT_VERSION=$(( CURRENT_VERSION + 1 ))
IMAGE_TAG="v${NEXT_VERSION}"
IMAGE_NAME="${DOCKERHUB_USERNAME}/pmis-keycloak"
FULL_IMAGE="${IMAGE_NAME}:${IMAGE_TAG}"
LATEST_IMAGE="${IMAGE_NAME}:latest"

export IMAGE_TAG

info "Previous version : v${CURRENT_VERSION}"
info "This deployment  : ${IMAGE_TAG}"
info "Full image name  : ${FULL_IMAGE}"

# ── DockerHub login ────────────────────────────────────────────────────────────
section "DockerHub authentication"

if docker system info 2>/dev/null | grep -q "Username:"; then
  success "Already logged in to DockerHub"
else
  info "Logging in as ${DOCKERHUB_USERNAME}..."
  docker login --username "${DOCKERHUB_USERNAME}" \
    || error "DockerHub login failed. Check your credentials."
  success "Logged in"
fi

# ── Build ──────────────────────────────────────────────────────────────────────
section "Building image"

docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" build keycloak

docker tag "pmis-keycloak:${KEYCLOAK_VERSION}" "${FULL_IMAGE}"
docker tag "pmis-keycloak:${KEYCLOAK_VERSION}" "${LATEST_IMAGE}"

success "Built and tagged: ${FULL_IMAGE}"
success "Built and tagged: ${LATEST_IMAGE}"

# ── Push ───────────────────────────────────────────────────────────────────────
section "Pushing to DockerHub"

docker push "${FULL_IMAGE}"
docker push "${LATEST_IMAGE}"
success "Pushed ${FULL_IMAGE}"
success "Pushed ${LATEST_IMAGE}"

# Version saved ONLY after successful push
echo "${NEXT_VERSION}" > "$VERSION_FILE"
success "version.txt updated → ${IMAGE_TAG}"

# ── Database (never wiped) ─────────────────────────────────────────────────────
section "PostgreSQL (data is never deleted on redeploy)"

DB_RUNNING=$(docker inspect --format='{{.State.Running}}' keycloak-db 2>/dev/null || echo "false")

if [[ "$DB_RUNNING" == "true" ]]; then
  success "PostgreSQL already running — keeping it alive (all data preserved)"
else
  info "Starting PostgreSQL..."
  docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" up -d keycloak-db

  info "Waiting for PostgreSQL to be ready..."
  for i in $(seq 1 20); do
    STATUS=$(docker inspect --format='{{.State.Health.Status}}' keycloak-db 2>/dev/null || echo "starting")
    if [[ "$STATUS" == "healthy" ]]; then
      success "PostgreSQL is healthy"
      break
    fi
    info "  Attempt $i/20 — status: $STATUS — waiting 5s..."
    sleep 5
    [[ $i -eq 20 ]] && error "PostgreSQL not healthy. Run: docker logs keycloak-db"
  done
fi

# ── Redeploy Keycloak + Nginx only ────────────────────────────────────────────
section "Redeploying Keycloak + Nginx"

info "Stopping old Keycloak and Nginx containers..."
docker stop keycloak keycloak-nginx 2>/dev/null || true
docker rm   keycloak keycloak-nginx 2>/dev/null || true
success "Old containers removed"

info "Starting Keycloak..."
docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" up -d keycloak

# ── KEY FIX: check Docker's own health status instead of host TCP ─────────────
# Port 8080 is only `expose:`d (internal Docker network only), not mapped to
# the host — so "bash -c exec 3<>/dev/tcp/127.0.0.1:8080" on the HOST always
# fails even when Keycloak is running fine. Instead we read the health status
# which Docker evaluates by running the check INSIDE the container itself.
info "Waiting for Keycloak to be healthy (up to 3 min)..."
for i in $(seq 1 18); do
  STATUS=$(docker inspect --format='{{.State.Health.Status}}' keycloak 2>/dev/null || echo "missing")
  if [[ "$STATUS" == "healthy" ]]; then
    success "Keycloak is healthy"
    break
  fi
  info "  Attempt $i/18 — health: $STATUS — waiting 10s..."
  sleep 10
  if [[ $i -eq 18 ]]; then
    warn "Keycloak not healthy after 3 min. Printing last 50 log lines..."
    docker logs keycloak --tail 50
    error "Keycloak failed to start. Check logs above."
  fi
done

info "Starting Nginx..."
docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" up -d nginx
success "Nginx started"

# ── Summary ────────────────────────────────────────────────────────────────────
section "Deployment complete ✅"

echo ""
echo -e "  ${GREEN}${BOLD}All services are running${RESET}"
echo ""
echo -e "  ${BOLD}Image pushed to DockerHub${RESET}"
echo -e "    ${CYAN}${FULL_IMAGE}${RESET}   ← this deployment"
echo -e "    ${CYAN}${LATEST_IMAGE}${RESET}          ← always newest"
echo ""
echo -e "  ${BOLD}Admin console${RESET}"
echo -e "    ${CYAN}http://${SERVER_IP}/${RESET}             (port 80)"
echo -e "    ${CYAN}http://${SERVER_IP}:${KEYCLOAK_HTTP_PORT}/${RESET}      (port ${KEYCLOAK_HTTP_PORT})"
echo ""
echo -e "  ${BOLD}Credentials${RESET}"
echo -e "    Username : ${KEYCLOAK_ADMIN_USER}"
echo -e "    Password : ${KEYCLOAK_ADMIN_PASSWORD}"
echo ""
echo -e "  ${BOLD}Version history${RESET}"
echo -e "    Previous : v${CURRENT_VERSION}"
echo -e "    Now live : ${IMAGE_TAG}"
echo -e "    Next run : v$(( NEXT_VERSION + 1 ))"
echo ""
echo -e "  ${BOLD}Container status${RESET}"
docker ps --filter "name=keycloak" \
  --format "    {{.Names}}\t{{.Status}}\t{{.Image}}"
echo ""
echo -e "  ${BOLD}Useful commands${RESET}"
echo -e "    Live logs  : docker logs -f keycloak"
echo -e "    DB shell   : docker exec -it keycloak-db psql -U keycloak keycloak"
echo -e "    Stop all   : docker compose -f keycloak/docker-compose.yml stop"
echo -e "    Start all  : docker compose -f keycloak/docker-compose.yml start"
echo ""
echo -e "  ${YELLOW}NOTE: 'docker compose down' stops containers but keeps DB volume.${RESET}"
echo -e "  ${RED}DANGER: 'docker compose down -v' permanently deletes ALL data.${RESET}"
echo ""

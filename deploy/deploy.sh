#!/usr/bin/env bash
# Installed root-owned as /usr/local/sbin/safety-deploy; never execute repo code via SSH.
set -Eeuo pipefail
umask 077

if [[ $# != 1 || ! "$1" =~ ^deploy\ ([0-9a-f]{40})$ ]]; then
  echo 'Expected: deploy <40-character commit SHA>' >&2
  exit 2
fi
sha="${BASH_REMATCH[1]}"
state=/var/lib/safety-deploy
config=/opt/safety-deploy/compose.yml
test -r "$config"
test -r /var/www/safety/backend/.env
mkdir -p "$state"
exec 9>"$state/deploy.lock"
flock -n 9 || { echo 'Another deployment is running' >&2; exit 1; }
COMPOSE=(docker compose --project-name safety --env-file /dev/null -f "$config")
docker network inspect traefik-public >/dev/null
docker network inspect dhost-database >/dev/null

# Require both previous containers, including the first transition from locally built images.
old_api="$(docker inspect --format '{{.Image}}' safety-api)"
old_frontend="$(docker inspect --format '{{.Image}}' safety-frontend)"
test -n "$old_api" && test -n "$old_frontend"

api="ghcr.io/tulubyev/global-safety-index-api:$sha"
frontend="ghcr.io/tulubyev/global-safety-index-frontend:$sha"
docker pull "$api"
docker pull "$frontend"
export SAFETY_API_IMAGE="$(docker image inspect --format '{{index .RepoDigests 0}}' "$api")"
export SAFETY_FRONTEND_IMAGE="$(docker image inspect --format '{{index .RepoDigests 0}}' "$frontend")"
[[ "$SAFETY_API_IMAGE" =~ ^ghcr.io/tulubyev/global-safety-index-api@sha256:[0-9a-f]{64}$ ]]
[[ "$SAFETY_FRONTEND_IMAGE" =~ ^ghcr.io/tulubyev/global-safety-index-frontend@sha256:[0-9a-f]{64}$ ]]
"${COMPOSE[@]}" config --quiet

docker tag "$old_api" safety-rollback-api:previous
docker tag "$old_frontend" safety-rollback-frontend:previous

save_state() {
  printf 'SAFETY_API_IMAGE=%s\nSAFETY_FRONTEND_IMAGE=%s\n' \
    "$SAFETY_API_IMAGE" "$SAFETY_FRONTEND_IMAGE" > "$state/current.env.tmp"
  mv "$state/current.env.tmp" "$state/current.env"
}
check_app() {
  docker exec safety-api node -e '
    fetch("http://localhost:3001/api/meta", {signal: AbortSignal.timeout(15000)})
      .then(async r => {if (!r.ok) throw Error("HTTP " + r.status); return r.json()})
      .then(d => {if (!(d.countries > 0) || !d.updated) throw Error("Database has no usable data")})
      .catch(e => {console.error(e.message); process.exit(1)});
  ' && docker exec safety-frontend wget -q -T 15 -O /dev/null http://127.0.0.1:3000/
}
check_ingress() {
  # Verify this server's actual TLS/Traefik routes before disarming rollback.
  local args=(--fail --silent --show-error --retry 4 --retry-delay 2
    --retry-connrefused --max-time 20
    --resolve worldsafetyindex.org:443:127.0.0.1)
  curl "${args[@]}" https://worldsafetyindex.org/ --output /dev/null &&
  curl "${args[@]}" https://worldsafetyindex.org/api/meta --output "$state/meta.json.tmp" &&
  python3 - "$state/meta.json.tmp" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    data = json.load(f)
assert data['countries'] > 0 and data['updated'], 'Missing database metadata at HTTPS ingress'
PY
}
rollback() {
  trap - ERR HUP INT TERM
  echo 'Deployment failed; restoring previous images' >&2
  export SAFETY_API_IMAGE=safety-rollback-api:previous
  export SAFETY_FRONTEND_IMAGE=safety-rollback-frontend:previous
  if "${COMPOSE[@]}" up -d --no-build --pull never --wait --wait-timeout 180 \
      safety-api safety-frontend && check_app; then
    save_state
    echo 'Previous application restored' >&2
  else
    echo 'ROLLBACK FAILED: inspect containers and restore manually' >&2
  fi
  exit 1
}
trap rollback ERR HUP INT TERM
"${COMPOSE[@]}" up -d --no-build --pull never --wait --wait-timeout 180 \
  safety-api safety-frontend
check_app
check_ingress
save_state
trap - ERR HUP INT TERM
echo "Deployed $sha"

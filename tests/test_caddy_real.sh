#!/usr/bin/env bash
# Roda deploy-stack.sh com Docker e Caddy reais: o docker simulado de
# test_deploy.sh não interpreta o Caddyfile e não detecta snippets quebrados.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CADDY_IMAGE="${CADDY_IMAGE:-caddy:2.11.4-alpine}"
PROJECT="autodeploy-test-$$"
WORK="$(mktemp -d)"

cleanup() {
  docker compose -p "$PROJECT" down -t 1 --rmi local >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

die() {
  echo "FAIL: $1" >&2
  [[ -f "$WORK/out.log" ]] && tail -n 15 "$WORK/out.log" >&2
  exit 1
}

docker info >/dev/null 2>&1 || die "este teste exige um daemon Docker acessível"

# Mesma estrutura do vps-infra: só snippets, nenhum site
write_caddyfile() {
  local directive="$1"
  cat > "$WORK/seed/caddy/Caddyfile" <<EOF
(common_config) {
	$directive
}

(authentik_auth) {
	forward_auth http://authentik-server:9000 {
		uri /outpost.goauthentik.io/auth/caddy
		copy_headers X-Authentik-Username
	}
}

(protected_config) {
	import common_config
	import authentik_auth
}
EOF
}

push_and_deploy() {
  git -C "$WORK/seed" add -A
  git -C "$WORK/seed" -c user.name=Test -c user.email=test@example.com commit -q -m "$1"
  git -C "$WORK/seed" push -q origin main
  REPO_URL="file://$WORK/remote.git" STACK_DIR="$WORK/opt" \
    bash -s < "$ROOT_DIR/scripts/deploy-stack.sh" > "$WORK/out.log" 2>&1
}

container_id() { docker compose -p "$PROJECT" ps -q caddy; }

git init -q --bare -b main "$WORK/remote.git"
git init -q -b main "$WORK/seed"
git -C "$WORK/seed" remote add origin "$WORK/remote.git"
mkdir -p "$WORK/seed/caddy"
cat > "$WORK/seed/caddy/docker-compose.yml" <<EOF
name: $PROJECT
services:
  caddy:
    image: $CADDY_IMAGE
    command: ["sleep", "300"]
    init: true
    network_mode: none
    volumes: ["./Caddyfile:/etc/caddy/Caddyfile:ro"]
EOF
write_caddyfile 'header -Server'
push_and_deploy "initial"

write_caddyfile 'header ?X-Frame-Options "SAMEORIGIN"'
push_and_deploy "valid snippet" || die "snippet válido deveria passar"
good_id="$(container_id)"
[[ -n "$good_id" ]] || die "o Caddy deveria estar no ar"
echo "PASS: snippet válido é aceito e o Caddy é recriado"

write_caddyfile 'diretiva_inexistente on'
if push_and_deploy "broken snippet"; then
  die "diretiva inexistente em common_config deveria reprovar o deploy"
fi
grep -q 'diretiva_inexistente' "$WORK/out.log" || die "o erro deveria citar a diretiva"
[[ "$(container_id)" == "$good_id" ]] || die "o Caddy em execução não deveria ser tocado"
grep -q 'X-Frame-Options' "$WORK/opt/caddy/Caddyfile" || die "o Caddyfile anterior deveria voltar"
echo "PASS: snippet quebrado que nenhum site importa reprova o deploy"

echo "ALL real Caddy tests passed."

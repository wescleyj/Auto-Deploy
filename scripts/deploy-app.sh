#!/usr/bin/env bash
set -euo pipefail

REPO_URL="${REPO_URL:?REPO_URL is required}"
APP_DIR="${APP_DIR:?APP_DIR is required}"
BRANCH="${BRANCH:-main}"
COMPOSE_FILE="${COMPOSE_FILE:-docker-compose.yml}"
GITHUB_TOKEN="${GITHUB_TOKEN:-}"
PRUNE_IMAGES="${PRUNE_IMAGES:-false}"

# Um deploy por vez na VPS, seja da stack ou de um app. A trava fica na VPS porque o
# "concurrency" do GitHub vale só dentro de um repositório.
LOCK_FILE="${LOCK_FILE:-$HOME/.auto-deploy.lock}"
exec 9> "$LOCK_FILE"
if ! flock -w "${LOCK_TIMEOUT:-900}" 9; then
  echo "ERROR: another deploy is still running; nothing was changed." >&2
  exit 1
fi

git_auth() {
  if [[ -n "$GITHUB_TOKEN" && "$REPO_URL" == https://github.com/* ]]; then
    local auth_b64
    auth_b64="$(printf 'x-access-token:%s' "$GITHUB_TOKEN" | base64 | tr -d '\n')"
    git -c "http.https://github.com/.extraheader=Authorization: Basic ${auth_b64}" "$@"
  else
    git "$@"
  fi
}

if [[ ! -d "$APP_DIR/.git" ]]; then
  echo "==> First deploy: cloning $REPO_URL ($BRANCH) into $APP_DIR"
  mkdir -p "$(dirname "$APP_DIR")"
  git_auth clone --branch "$BRANCH" --single-branch "$REPO_URL" "$APP_DIR"
else
  echo "==> Updating $APP_DIR from origin/$BRANCH"
  git_auth -C "$APP_DIR" fetch origin "$BRANCH"
  git -C "$APP_DIR" reset --hard "origin/$BRANCH"
fi

echo "==> Running docker compose in $APP_DIR"
(
  cd "$APP_DIR"
  docker compose -f "$COMPOSE_FILE" up -d --build --remove-orphans
  if [[ "$PRUNE_IMAGES" == "true" ]]; then
    docker image prune -f
  fi
)

echo "==> Deploy app finished: $APP_DIR"

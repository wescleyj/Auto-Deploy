#!/usr/bin/env bash
set -euo pipefail

REPO_URL="${REPO_URL:?REPO_URL is required}"
STACK_DIR="${STACK_DIR:?STACK_DIR is required}"
BRANCH="${BRANCH:-main}"
EXCLUDE_SERVICES="${EXCLUDE_SERVICES:-portifolio}"
PREV_COMMIT="${PREV_COMMIT:-}"
FORCE_SERVICE="${FORCE_SERVICE:-}"
GITHUB_TOKEN="${GITHUB_TOKEN:-}"

ZERO_SHA="0000000000000000000000000000000000000000"

git_auth() {
  if [[ -n "$GITHUB_TOKEN" && "$REPO_URL" == https://github.com/* ]]; then
    local auth_b64
    auth_b64="$(printf 'x-access-token:%s' "$GITHUB_TOKEN" | base64 | tr -d '\n')"
    git -c "http.https://github.com/.extraheader=Authorization: Basic ${auth_b64}" "$@"
  else
    git "$@"
  fi
}

has_compose_file() {
  local dir="$1"
  [[ -f "$dir/docker-compose.yml" || -f "$dir/compose.yml" ]]
}

is_excluded() {
  local target="$1"
  local item trimmed
  IFS=',' read -ra items <<< "$EXCLUDE_SERVICES"
  for item in "${items[@]}"; do
    trimmed="${item#"${item%%[![:space:]]*}"}"
    trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
    if [[ -n "$trimmed" && "$trimmed" == "$target" ]]; then
      return 0
    fi
  done
  return 1
}

LOCAL_BEFORE=""
if [[ ! -d "$STACK_DIR/.git" ]]; then
  echo "==> First deploy: initializing $STACK_DIR from $REPO_URL ($BRANCH)"
  mkdir -p "$STACK_DIR"
  git -C "$STACK_DIR" init -b "$BRANCH"
  git -C "$STACK_DIR" remote add origin "$REPO_URL"
  git_auth -C "$STACK_DIR" fetch origin "$BRANCH"
  git -C "$STACK_DIR" checkout -f -B "$BRANCH" "origin/$BRANCH"
else
  LOCAL_BEFORE="$(git -C "$STACK_DIR" rev-parse HEAD 2>/dev/null || true)"
  echo "==> Updating stack $STACK_DIR from origin/$BRANCH"
  git_auth -C "$STACK_DIR" fetch origin "$BRANCH"
  git -C "$STACK_DIR" reset --hard "origin/$BRANCH"
fi

BEFORE=""
if [[ -n "$PREV_COMMIT" && "$PREV_COMMIT" != "$ZERO_SHA" ]] && git -C "$STACK_DIR" cat-file -e "${PREV_COMMIT}^{commit}" 2>/dev/null; then
  BEFORE="$PREV_COMMIT"
elif [[ -n "$LOCAL_BEFORE" ]]; then
  BEFORE="$LOCAL_BEFORE"
fi

deploy_service() {
  local svc="$1"
  local svc_dir="$STACK_DIR/$svc"

  if is_excluded "$svc"; then
    echo "==> Skipping excluded service: $svc"
    return 0
  fi

  if ! has_compose_file "$svc_dir"; then
    echo "==> Skipping $svc (no docker-compose.yml found)"
    return 0
  fi

  if [[ "$svc" == "caddy" && -n "$BEFORE" && -z "$FORCE_SERVICE" ]]; then
    local caddy_files non_caddyfile=0 f
    caddy_files="$(git -C "$STACK_DIR" diff --name-only "$BEFORE" HEAD -- "caddy/")"
    while IFS= read -r f; do
      [[ -z "$f" ]] && continue
      if [[ "$f" != "caddy/Caddyfile" ]]; then
        non_caddyfile=1
        break
      fi
    done <<< "$caddy_files"

    if [[ -n "$caddy_files" && "$non_caddyfile" -eq 0 ]]; then
      echo "==> Reloading caddy (only caddy/Caddyfile changed)"
      if (cd "$svc_dir" && docker compose exec -T caddy caddy reload --config /etc/caddy/Caddyfile); then
        return 0
      fi
      echo "==> caddy reload failed, falling back to docker compose up -d"
    fi
  fi

  echo "==> Deploying service: $svc"
  (cd "$svc_dir" && docker compose up -d --build --remove-orphans)
}

if [[ -n "$FORCE_SERVICE" ]]; then
  if [[ "$FORCE_SERVICE" == "all" ]]; then
    for d in "$STACK_DIR"/*/; do
      [[ -d "$d" ]] || continue
      svc="$(basename "$d")"
      deploy_service "$svc"
    done
  else
    deploy_service "$FORCE_SERVICE"
  fi
  echo "==> Deploy stack finished (forced: $FORCE_SERVICE)"
  exit 0
fi

if [[ -z "$BEFORE" ]]; then
  echo "==> No previous commit available; skipping automatic service restart."
  exit 0
fi

CHANGED_SERVICES="$(
  git -C "$STACK_DIR" diff --name-only "$BEFORE" HEAD \
    | awk -F/ 'NF >= 2 { print $1 }' \
    | sort -u
)"

if [[ -z "$CHANGED_SERVICES" ]]; then
  echo "==> No service directories changed."
  exit 0
fi

while IFS= read -r svc; do
  [[ -z "$svc" ]] && continue
  deploy_service "$svc"
done <<< "$CHANGED_SERVICES"

echo "==> Deploy stack finished"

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

# Compara com os dois: o commit anterior ao push e o que estava na VPS. Se o deploy de um
# push anterior nem chegou à VPS, só o segundo mostra as mudanças dele.
BEFORE=()
if [[ -n "$PREV_COMMIT" && "$PREV_COMMIT" != "$ZERO_SHA" ]] && git -C "$STACK_DIR" cat-file -e "${PREV_COMMIT}^{commit}" 2>/dev/null; then
  BEFORE+=("$PREV_COMMIT")
fi
if [[ -n "$LOCAL_BEFORE" ]]; then
  BEFORE+=("$LOCAL_BEFORE")
fi

# Estado local do deploy, dentro de .git para sobreviver ao reset --hard:
# último commit cujo caddy/ validou e subiu, e serviços ainda por concluir.
CADDY_GOOD_REF="refs/auto-deploy/caddy-good"
PENDING_FILE="$STACK_DIR/.git/auto-deploy-pending"
CHANGED_FILES=""
RETRY=""

if [[ -n "$LOCAL_BEFORE" ]] && ! git -C "$STACK_DIR" rev-parse -q --verify "$CADDY_GOOD_REF" >/dev/null; then
  git -C "$STACK_DIR" update-ref "$CADDY_GOOD_REF" "$LOCAL_BEFORE"
fi

# O caddy só interpreta um snippet quando algum site o importa, e os sites vêm das
# labels. Por isso valida uma cópia temporária com um site de teste no final.
# O heredoc também evita que "compose run" consuma o stdin, que é este script.
validate_caddy() {
  docker compose run --rm --build --no-deps -T caddy \
    sh -c 'cat /etc/caddy/Caddyfile - > /tmp/validate.Caddyfile && caddy validate --config /tmp/validate.Caddyfile --adapter caddyfile' <<'EOF'

validate.invalid {
	import protected_config
	respond 204
}
EOF
}

# Não usa "caddy reload": com o caddy-docker-proxy os sites vêm das labels, e o
# Caddyfile só tem snippets, então o reload removeria todos os sites. Recriar o
# container também refaz o bind mount do Caddyfile, que o git troca por outro inode.
deploy_caddy() {
  local svc_dir="$1"

  echo "==> Validating caddy configuration"
  if ! (cd "$svc_dir" && validate_caddy); then
    echo "ERROR: caddy validation failed; the running container was not touched." >&2
    # Sem isto, qualquer "compose up" posterior (ex.: backup) subiria a versão inválida.
    if git -C "$STACK_DIR" restore --source="$CADDY_GOOD_REF" --staged --worktree -- caddy; then
      echo "==> Restored caddy/ from $(git -C "$STACK_DIR" rev-parse --short "$CADDY_GOOD_REF")" >&2
    else
      echo "WARNING: could not restore the previous caddy/ files." >&2
    fi
    return 1
  fi

  echo "==> Recreating caddy"
  (cd "$svc_dir" && docker compose up -d --force-recreate --remove-orphans) || return 1
  git -C "$STACK_DIR" update-ref "$CADDY_GOOD_REF" HEAD
}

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

  if [[ "$svc" == "caddy" ]]; then
    deploy_caddy "$svc_dir"
    return
  fi

  # O compose não percebe mudança no conteúdo dos arquivos montados, e o git troca cada
  # arquivo por outro inode, que o container não vê. O que falhou antes também é forçado.
  local args=()
  if grep -q "^$svc/config/" <<< "$CHANGED_FILES" || grep -qxF -- "$svc" <<< "$RETRY"; then
    args+=(--force-recreate)
  fi

  echo "==> Deploying service: $svc"
  (cd "$svc_dir" && docker compose up -d --build --remove-orphans "${args[@]}")
}

# Tenta todos os serviços, mesmo que algum falhe, e só então retorna erro. O que
# não concluir fica em PENDING_FILE e é tentado de novo no próximo deploy.
deploy_services() {
  local svc failed=()

  printf '%s\n' "$@" >> "$PENDING_FILE"
  for svc in "$@"; do
    if deploy_service "$svc"; then
      grep -vxF -- "$svc" "$PENDING_FILE" > "$PENDING_FILE.tmp" || true
      mv "$PENDING_FILE.tmp" "$PENDING_FILE"
    else
      echo "ERROR: deploy of $svc failed; continuing with the remaining services." >&2
      failed+=("$svc")
    fi
  done

  if [[ "${#failed[@]}" -gt 0 ]]; then
    echo "ERROR: failed services: ${failed[*]}" >&2
    return 1
  fi
}

if [[ -n "$FORCE_SERVICE" ]]; then
  SERVICES=("$FORCE_SERVICE")
  if [[ "$FORCE_SERVICE" == "all" ]]; then
    SERVICES=()
    for d in "$STACK_DIR"/*/; do
      [[ -d "$d" ]] || continue
      SERVICES+=("$(basename "$d")")
    done
  fi
  deploy_services "${SERVICES[@]}"
  echo "==> Deploy stack finished (forced: $FORCE_SERVICE)"
  exit 0
fi

if [[ "${#BEFORE[@]}" -eq 0 ]]; then
  echo "==> No previous commit available; skipping automatic service restart."
  exit 0
fi

touch "$PENDING_FILE"
RETRY="$(cat "$PENDING_FILE")"
# Nenhum container usa os .env.example nem os .md
CHANGED_FILES="$(
  for commit in "${BEFORE[@]}"; do git -C "$STACK_DIR" diff --name-only "$commit" HEAD; done |
    { grep -vE '(^|/)(\.env\.example|[^/]*\.md)$' || true; } | sort -u
)"
CHANGED_SERVICES="$(
  {
    awk -F/ 'NF >= 2 { print $1 }' <<< "$CHANGED_FILES"
    printf '%s\n' "$RETRY"
  } | sed '/^$/d' | sort -u
)"

if [[ -z "$CHANGED_SERVICES" ]]; then
  echo "==> No service directories changed."
  exit 0
fi

mapfile -t SERVICES <<< "$CHANGED_SERVICES"
deploy_services "${SERVICES[@]}"

echo "==> Deploy stack finished"

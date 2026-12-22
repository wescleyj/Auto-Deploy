#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEPLOY_APP="$ROOT_DIR/scripts/deploy-app.sh"
DEPLOY_STACK="$ROOT_DIR/scripts/deploy-stack.sh"

TMPDIR_BASE="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_BASE"' EXIT

FAILURES=0

pass() {
  echo "PASS: $1"
}

fail() {
  echo "FAIL: $1" >&2
  FAILURES=$((FAILURES + 1))
}

assert_eq() {
  local expected="$1" actual="$2" msg="$3"
  if [[ "$expected" != "$actual" ]]; then
    fail "$msg (expected='$expected', actual='$actual')"
    return 1
  fi
}

assert_file_contains() {
  local file="$1" needle="$2" msg="$3"
  if ! grep -Fq -- "$needle" "$file"; then
    fail "$msg (missing '$needle' in $file)"
    return 1
  fi
}

assert_file_not_contains() {
  local file="$1" needle="$2" msg="$3"
  if grep -Fq -- "$needle" "$file"; then
    fail "$msg (unexpected '$needle' in $file)"
    return 1
  fi
}

setup_mock_docker() {
  local mock_bin="$TMPDIR_BASE/mock-bin"
  mkdir -p "$mock_bin"
  cat > "$mock_bin/docker" <<'EOF'
#!/usr/bin/env bash
echo "$PWD :: docker $*" >> "$MOCK_DOCKER_LOG"
# Como o docker real, "compose run" consome o stdin herdado
if [[ "$1 $2" == "compose run" ]]; then cat > /dev/null; fi
if [[ -n "${MOCK_DOCKER_FAIL_ON:-}" && "$*" == *"$MOCK_DOCKER_FAIL_ON"* ]]; then exit 1; fi
exit 0
EOF
  chmod +x "$mock_bin/docker"
  export PATH="$mock_bin:$PATH"
}

setup_git_identity() {
  git config --global user.name "Test User" >/dev/null 2>&1 || true
  git config --global user.email "test@example.com" >/dev/null 2>&1 || true
}

commit_all() {
  local dir="$1" msg="$2"
  git -C "$dir" add -A
  git -C "$dir" -c user.name="Test" -c user.email="test@example.com" commit -q -m "$msg"
}

setup_mock_docker
# Cada execução dos testes usa a sua trava
export HOME="$TMPDIR_BASE"

# ------------------------------------------------------------------------------
# Scenario 1: First deploy clones repo, runs compose, does not leak token
# ------------------------------------------------------------------------------
scenario_1() {
  local work="$TMPDIR_BASE/s1"
  mkdir -p "$work"
  git init --bare -b main "$work/remote.git" >/dev/null 2>&1
  git init -b main "$work/seed" >/dev/null 2>&1
  echo "v1" > "$work/seed/app.txt"
  echo "services: {}" > "$work/seed/docker-compose.yml"
  commit_all "$work/seed" "initial"
  git -C "$work/seed" remote add origin "$work/remote.git"
  git -C "$work/seed" push -q origin main

  export MOCK_DOCKER_LOG="$work/docker.log"
  : > "$MOCK_DOCKER_LOG"

  REPO_URL="file://$work/remote.git" \
  BRANCH="main" \
  APP_DIR="$work/opt/myapp" \
  COMPOSE_FILE="docker-compose.yml" \
  GITHUB_TOKEN="ghs_dummy_token_123" \
  PRUNE_IMAGES="false" \
  bash "$DEPLOY_APP"

  assert_eq "v1" "$(cat "$work/opt/myapp/app.txt")" "S1 app.txt cloned"
  assert_file_contains "$MOCK_DOCKER_LOG" "$work/opt/myapp :: docker compose -f docker-compose.yml up -d --build --remove-orphans" "S1 compose up called"
  assert_file_not_contains "$work/opt/myapp/.git/config" "ghs_dummy_token_123" "S1 token not stored in .git/config"
  pass "Scenario 1: First deploy clones and does not leak token"
}

# ------------------------------------------------------------------------------
# Scenario 2: Subsequent deploy preserves .env and data/ while updating tracked files
# ------------------------------------------------------------------------------
scenario_2() {
  local work="$TMPDIR_BASE/s2"
  mkdir -p "$work"
  git init --bare -b main "$work/remote.git" >/dev/null 2>&1
  git init -b main "$work/seed" >/dev/null 2>&1
  printf ".env\ndata/\n" > "$work/seed/.gitignore"
  echo "v1" > "$work/seed/app.txt"
  echo "services: {}" > "$work/seed/docker-compose.yml"
  commit_all "$work/seed" "initial"
  git -C "$work/seed" remote add origin "$work/remote.git"
  git -C "$work/seed" push -q origin main

  export MOCK_DOCKER_LOG="$work/docker.log"
  : > "$MOCK_DOCKER_LOG"

  REPO_URL="file://$work/remote.git" APP_DIR="$work/opt/myapp" bash "$DEPLOY_APP"
  echo "SECRET=keep" > "$work/opt/myapp/.env"
  mkdir -p "$work/opt/myapp/data"
  echo "persist" > "$work/opt/myapp/data/keep.txt"

  echo "v2" > "$work/seed/app.txt"
  commit_all "$work/seed" "update v2"
  git -C "$work/seed" push -q origin main

  : > "$MOCK_DOCKER_LOG"
  REPO_URL="file://$work/remote.git" APP_DIR="$work/opt/myapp" bash "$DEPLOY_APP"

  assert_eq "v2" "$(cat "$work/opt/myapp/app.txt")" "S2 app.txt updated"
  assert_eq "SECRET=keep" "$(cat "$work/opt/myapp/.env")" "S2 .env preserved"
  assert_eq "persist" "$(cat "$work/opt/myapp/data/keep.txt")" "S2 data/keep.txt preserved"
  assert_file_contains "$MOCK_DOCKER_LOG" "$work/opt/myapp :: docker compose -f docker-compose.yml up -d --build --remove-orphans" "S2 compose up called"
  pass "Scenario 2: Subsequent deploy preserves .env and data/"
}

create_stack_repo() {
  local work="$1"
  mkdir -p "$work"
  git init --bare -b main "$work/remote.git" >/dev/null 2>&1
  git init -b main "$work/seed" >/dev/null 2>&1
  printf "*.env\n**/data/\n" > "$work/seed/.gitignore"
  echo "# infra" > "$work/seed/README.md"
  for svc in caddy vaultwarden authentik homepage portifolio; do
    mkdir -p "$work/seed/$svc"
    echo "services: {}" > "$work/seed/$svc/docker-compose.yml"
  done
  echo ":80 {}" > "$work/seed/caddy/Caddyfile"
  mkdir -p "$work/seed/homepage/config"
  echo "title: v1" > "$work/seed/homepage/config/settings.yaml"
  commit_all "$work/seed" "initial stack"
  git -C "$work/seed" remote add origin "$work/remote.git"
  git -C "$work/seed" push -q origin main
}

# ------------------------------------------------------------------------------
# Scenario 3: deploy-stack ignores README.md and excluded portifolio/
# ------------------------------------------------------------------------------
scenario_3() {
  local work="$TMPDIR_BASE/s3"
  create_stack_repo "$work"

  export MOCK_DOCKER_LOG="$work/docker.log"
  : > "$MOCK_DOCKER_LOG"

  git clone -q "file://$work/remote.git" "$work/opt"
  local before
  before="$(git -C "$work/seed" rev-parse HEAD)"

  echo "updated docs" >> "$work/seed/README.md"
  echo "# touch portifolio" >> "$work/seed/portifolio/docker-compose.yml"
  commit_all "$work/seed" "docs and excluded app"
  git -C "$work/seed" push -q origin main

  REPO_URL="file://$work/remote.git" \
  STACK_DIR="$work/opt" \
  EXCLUDE_SERVICES="portifolio" \
  PREV_COMMIT="$before" \
  bash "$DEPLOY_STACK"

  if [[ -s "$MOCK_DOCKER_LOG" ]]; then
    fail "S3 expected no docker calls, got: $(cat "$MOCK_DOCKER_LOG")"
    return 1
  fi
  pass "Scenario 3: deploy-stack ignores README.md and portifolio/"
}

CADDY_VALIDATE="docker compose run --rm --build --no-deps -T caddy sh -c cat /etc/caddy/Caddyfile - > /tmp/validate.Caddyfile && caddy validate --config /tmp/validate.Caddyfile --adapter caddyfile"
CADDY_RECREATE="docker compose up -d --force-recreate --remove-orphans"

# ------------------------------------------------------------------------------
# Scenario 4: only caddy/Caddyfile changes -> validate, then recreate (never reload)
# ------------------------------------------------------------------------------
scenario_4() {
  local work="$TMPDIR_BASE/s4"
  create_stack_repo "$work"

  export MOCK_DOCKER_LOG="$work/docker.log"
  : > "$MOCK_DOCKER_LOG"

  git clone -q "file://$work/remote.git" "$work/opt"
  local before
  before="$(git -C "$work/seed" rev-parse HEAD)"

  echo ":80 { respond ok }" > "$work/seed/caddy/Caddyfile"
  commit_all "$work/seed" "update caddyfile"
  git -C "$work/seed" push -q origin main

  REPO_URL="file://$work/remote.git" \
  STACK_DIR="$work/opt" \
  EXCLUDE_SERVICES="portifolio" \
  PREV_COMMIT="$before" \
  bash "$DEPLOY_STACK"

  local expected
  expected="$(printf '%s\n%s' "$work/opt/caddy :: $CADDY_VALIDATE" "$work/opt/caddy :: $CADDY_RECREATE")"
  assert_eq "$expected" "$(cat "$MOCK_DOCKER_LOG")" "S4 validates, then recreates, and nothing else"
  pass "Scenario 4: Caddyfile change validates and recreates only Caddy"
}

# ------------------------------------------------------------------------------
# Scenario 5: deploy-stack updates only homepage/ and supports FORCE_SERVICE
# ------------------------------------------------------------------------------
scenario_5() {
  local work="$TMPDIR_BASE/s5"
  create_stack_repo "$work"

  export MOCK_DOCKER_LOG="$work/docker.log"
  : > "$MOCK_DOCKER_LOG"

  git clone -q "file://$work/remote.git" "$work/opt"
  local before
  before="$(git -C "$work/seed" rev-parse HEAD)"

  echo "title: v2" > "$work/seed/homepage/config/settings.yaml"
  commit_all "$work/seed" "update homepage"
  git -C "$work/seed" push -q origin main

  REPO_URL="file://$work/remote.git" \
  STACK_DIR="$work/opt" \
  EXCLUDE_SERVICES="portifolio" \
  PREV_COMMIT="$before" \
  bash "$DEPLOY_STACK"

  assert_file_contains "$MOCK_DOCKER_LOG" "$work/opt/homepage :: docker compose up -d --build --remove-orphans" "S5 homepage restarted"
  assert_file_not_contains "$MOCK_DOCKER_LOG" "caddy" "S5 caddy untouched"
  assert_file_not_contains "$MOCK_DOCKER_LOG" "vaultwarden" "S5 vaultwarden untouched"

  : > "$MOCK_DOCKER_LOG"
  REPO_URL="file://$work/remote.git" \
  STACK_DIR="$work/opt" \
  EXCLUDE_SERVICES="portifolio" \
  FORCE_SERVICE="vaultwarden" \
  bash "$DEPLOY_STACK"

  assert_file_contains "$MOCK_DOCKER_LOG" "$work/opt/vaultwarden :: docker compose up -d --build --remove-orphans" "S5 force vaultwarden"
  assert_file_not_contains "$MOCK_DOCKER_LOG" "homepage" "S5 homepage untouched on force"
  pass "Scenario 5: deploy-stack updates only changed service and supports FORCE_SERVICE"
}

# ------------------------------------------------------------------------------
# Scenario 6: invalid Caddy config -> deploy fails, Caddy untouched, old config back
# ------------------------------------------------------------------------------
scenario_6() {
  local work="$TMPDIR_BASE/s6"
  create_stack_repo "$work"

  export MOCK_DOCKER_LOG="$work/docker.log"
  : > "$MOCK_DOCKER_LOG"

  git clone -q "file://$work/remote.git" "$work/opt"
  local before status=0
  before="$(git -C "$work/seed" rev-parse HEAD)"

  echo "broken {" > "$work/seed/caddy/Caddyfile"
  commit_all "$work/seed" "break caddyfile"
  git -C "$work/seed" push -q origin main

  MOCK_DOCKER_FAIL_ON="caddy validate" \
  REPO_URL="file://$work/remote.git" \
  STACK_DIR="$work/opt" \
  PREV_COMMIT="$before" \
  bash "$DEPLOY_STACK" || status=$?

  if [[ "$status" -eq 0 ]]; then
    fail "S6 deploy must fail when validation fails"
    return 1
  fi
  assert_file_contains "$MOCK_DOCKER_LOG" "caddy validate" "S6 validation ran"
  assert_file_not_contains "$MOCK_DOCKER_LOG" "compose up" "S6 running Caddy untouched"
  assert_eq ":80 {}" "$(cat "$work/opt/caddy/Caddyfile")" "S6 previous Caddyfile restored on disk"
  pass "Scenario 6: invalid Caddy config fails the deploy and restores the previous one"
}

# ------------------------------------------------------------------------------
# Scenario 7: script piped to 'bash -s' (as the workflow does) deploys every service
# ------------------------------------------------------------------------------
scenario_7() {
  local work="$TMPDIR_BASE/s7"
  create_stack_repo "$work"

  export MOCK_DOCKER_LOG="$work/docker.log"
  : > "$MOCK_DOCKER_LOG"

  git clone -q "file://$work/remote.git" "$work/opt"
  local before output
  before="$(git -C "$work/seed" rev-parse HEAD)"

  echo ":80 { respond ok }" > "$work/seed/caddy/Caddyfile"
  echo "# v2" >> "$work/seed/vaultwarden/docker-compose.yml"
  commit_all "$work/seed" "update caddy and vaultwarden"
  git -C "$work/seed" push -q origin main

  output="$(REPO_URL="file://$work/remote.git" \
    STACK_DIR="$work/opt" \
    PREV_COMMIT="$before" \
    bash -s < "$DEPLOY_STACK")"

  assert_file_contains "$MOCK_DOCKER_LOG" "$work/opt/caddy :: $CADDY_RECREATE" "S7 caddy recreated"
  assert_file_contains "$MOCK_DOCKER_LOG" "$work/opt/vaultwarden :: docker compose up -d --build --remove-orphans" "S7 vaultwarden deployed after caddy"
  if [[ "$output" != *"==> Deploy stack finished"* ]]; then
    fail "S7 script did not run to the end"
    return 1
  fi
  pass "Scenario 7: validation does not swallow the piped script or service list"
}

# ------------------------------------------------------------------------------
# Scenario 8: FORCE_SERVICE=caddy also validates and recreates
# ------------------------------------------------------------------------------
scenario_8() {
  local work="$TMPDIR_BASE/s8"
  create_stack_repo "$work"

  export MOCK_DOCKER_LOG="$work/docker.log"
  : > "$MOCK_DOCKER_LOG"

  git clone -q "file://$work/remote.git" "$work/opt"

  REPO_URL="file://$work/remote.git" \
  STACK_DIR="$work/opt" \
  FORCE_SERVICE="caddy" \
  bash "$DEPLOY_STACK"

  local expected
  expected="$(printf '%s\n%s' "$work/opt/caddy :: $CADDY_VALIDATE" "$work/opt/caddy :: $CADDY_RECREATE")"
  assert_eq "$expected" "$(cat "$MOCK_DOCKER_LOG")" "S8 forced caddy validates, then recreates"
  pass "Scenario 8: FORCE_SERVICE=caddy validates and recreates"
}

# Publica no remoto o que mudou em seed/ e roda o deploy como um push novo
push_and_deploy() {
  local work="$1" msg="$2" before
  before="$(git -C "$work/seed" rev-parse HEAD)"
  commit_all "$work/seed" "$msg"
  git -C "$work/seed" push -q origin main
  : > "$MOCK_DOCKER_LOG"
  REPO_URL="file://$work/remote.git" STACK_DIR="$work/opt" PREV_COMMIT="$before" \
    bash "$DEPLOY_STACK" > "$work/out.log" 2>&1
}

# ------------------------------------------------------------------------------
# Scenario 9: a failing service does not stop the next ones; deploy ends in error
# ------------------------------------------------------------------------------
scenario_9() {
  local work="$TMPDIR_BASE/s9" status=0
  create_stack_repo "$work"
  export MOCK_DOCKER_LOG="$work/docker.log"
  git clone -q "file://$work/remote.git" "$work/opt"

  echo "broken {" > "$work/seed/caddy/Caddyfile"
  echo "# v2" >> "$work/seed/vaultwarden/docker-compose.yml"
  MOCK_DOCKER_FAIL_ON="caddy validate" push_and_deploy "$work" "break caddy, update vaultwarden" || status=$?

  assert_file_contains "$MOCK_DOCKER_LOG" "$work/opt/vaultwarden :: docker compose up" "S9 vaultwarden deployed after caddy failed"
  if [[ "$status" -eq 0 ]]; then
    fail "S9 deploy must end in error"
    return 1
  fi
  assert_file_contains "$work/out.log" "ERROR: failed services: caddy" "S9 failed service listed"
  pass "Scenario 9: remaining services are deployed and the failure is reported at the end"
}

# ------------------------------------------------------------------------------
# Scenario 10: two failures in a row still restore the last config that worked
# ------------------------------------------------------------------------------
scenario_10() {
  local work="$TMPDIR_BASE/s10"
  create_stack_repo "$work"
  export MOCK_DOCKER_LOG="$work/docker.log"
  git clone -q "file://$work/remote.git" "$work/opt"

  echo ":80 { respond good }" > "$work/seed/caddy/Caddyfile"
  push_and_deploy "$work" "good caddyfile"

  local n
  for n in 1 2; do
    echo "broken$n {" > "$work/seed/caddy/Caddyfile"
    if MOCK_DOCKER_FAIL_ON="caddy validate" push_and_deploy "$work" "broken $n"; then
      fail "S10 broken deploy $n must fail"
      return 1
    fi
    assert_eq ":80 { respond good }" "$(cat "$work/opt/caddy/Caddyfile")" "S10 last good Caddyfile on disk after failure $n"
  done
  pass "Scenario 10: consecutive failures restore the last good Caddyfile"
}

# ------------------------------------------------------------------------------
# Scenario 11: a failed service is retried by the next push, until it succeeds
# ------------------------------------------------------------------------------
scenario_11() {
  local work="$TMPDIR_BASE/s11"
  create_stack_repo "$work"
  export MOCK_DOCKER_LOG="$work/docker.log"
  git clone -q "file://$work/remote.git" "$work/opt"

  echo "broken {" > "$work/seed/caddy/Caddyfile"
  MOCK_DOCKER_FAIL_ON="caddy validate" push_and_deploy "$work" "break caddy" || true

  # Push sem relação com o Caddy: não pode deixar o arquivo inválido em disco
  echo "title: v2" > "$work/seed/homepage/config/settings.yaml"
  if MOCK_DOCKER_FAIL_ON="caddy validate" push_and_deploy "$work" "homepage v2"; then
    fail "S11 deploy must stay in error while caddy is broken"
    return 1
  fi
  assert_file_contains "$MOCK_DOCKER_LOG" "$work/opt/homepage :: docker compose up" "S11 homepage deployed"
  assert_eq ":80 {}" "$(cat "$work/opt/caddy/Caddyfile")" "S11 good Caddyfile still on disk"

  echo "title: v3" > "$work/seed/homepage/config/settings.yaml"
  push_and_deploy "$work" "homepage v3"
  assert_file_contains "$MOCK_DOCKER_LOG" "$CADDY_RECREATE" "S11 pending caddy retried"

  echo "docs" >> "$work/seed/README.md"
  push_and_deploy "$work" "docs only"
  assert_eq "" "$(cat "$MOCK_DOCKER_LOG")" "S11 nothing pending after success"
  pass "Scenario 11: failed services are retried on the next push until they succeed"
}

# ------------------------------------------------------------------------------
# Scenario 12: arquivos que nenhum container usa não recriam serviço
# ------------------------------------------------------------------------------
scenario_12() {
  local work="$TMPDIR_BASE/s12"
  create_stack_repo "$work"
  export MOCK_DOCKER_LOG="$work/docker.log"
  git clone -q "file://$work/remote.git" "$work/opt"

  echo "A=1" > "$work/seed/caddy/.env.example"
  echo "nota" > "$work/seed/caddy/NOTAS.md"
  push_and_deploy "$work" "docs do caddy"
  assert_eq "" "$(cat "$MOCK_DOCKER_LOG")" "S12 .env.example and .md do not touch caddy"

  echo ":80 { respond x }" > "$work/seed/caddy/Caddyfile"
  echo "B=1" >> "$work/seed/caddy/.env.example"
  push_and_deploy "$work" "caddyfile e exemplo"
  assert_file_contains "$MOCK_DOCKER_LOG" "$CADDY_RECREATE" "S12 a real change still recreates caddy"
  pass "Scenario 12: .env.example and .md files do not trigger a deploy"
}

# ------------------------------------------------------------------------------
# Scenario 13: mudança em <serviço>/config recria o container, que não a veria
# ------------------------------------------------------------------------------
scenario_13() {
  local work="$TMPDIR_BASE/s13"
  create_stack_repo "$work"
  export MOCK_DOCKER_LOG="$work/docker.log"
  git clone -q "file://$work/remote.git" "$work/opt"

  echo "title: v2" > "$work/seed/homepage/config/settings.yaml"
  echo "# x" >> "$work/seed/vaultwarden/docker-compose.yml"
  push_and_deploy "$work" "config do homepage"
  assert_file_contains "$MOCK_DOCKER_LOG" "$work/opt/homepage :: docker compose up -d --build --remove-orphans --force-recreate" "S13 homepage force-recreated"
  assert_eq "$work/opt/vaultwarden :: docker compose up -d --build --remove-orphans" "$(grep vaultwarden "$MOCK_DOCKER_LOG")" "S13 vaultwarden not forced"

  echo "title: v3" > "$work/seed/homepage/config/settings.yaml"
  MOCK_DOCKER_FAIL_ON="up -d" push_and_deploy "$work" "falha" 2> /dev/null || true
  echo "docs" >> "$work/seed/README.md"
  push_and_deploy "$work" "nova tentativa"
  assert_file_contains "$MOCK_DOCKER_LOG" "$work/opt/homepage :: docker compose up -d --build --remove-orphans --force-recreate" "S13 retry is also forced"
  pass "Scenario 13: config changes force the container to be recreated"
}

# ------------------------------------------------------------------------------
# Scenario 14: um push cujo deploy nem chegou à VPS entra no deploy seguinte
# ------------------------------------------------------------------------------
scenario_14() {
  local work="$TMPDIR_BASE/s14" before
  create_stack_repo "$work"
  export MOCK_DOCKER_LOG="$work/docker.log"
  git clone -q "file://$work/remote.git" "$work/opt"

  echo "# x" >> "$work/seed/homepage/docker-compose.yml"
  commit_all "$work/seed" "deploy perdido"
  before="$(git -C "$work/seed" rev-parse HEAD)"
  echo "# x" >> "$work/seed/vaultwarden/docker-compose.yml"
  commit_all "$work/seed" "seguinte"
  git -C "$work/seed" push -q origin main
  : > "$MOCK_DOCKER_LOG"
  REPO_URL="file://$work/remote.git" STACK_DIR="$work/opt" PREV_COMMIT="$before" bash "$DEPLOY_STACK"
  assert_file_contains "$MOCK_DOCKER_LOG" "$work/opt/homepage ::" "S14 lost change deployed"
  assert_file_contains "$MOCK_DOCKER_LOG" "$work/opt/vaultwarden ::" "S14 current change deployed"
  pass "Scenario 14: changes from a deploy that never reached the VPS are not lost"
}

# ------------------------------------------------------------------------------
# Scenario 15: dois deploys (stack e app) nunca rodam ao mesmo tempo
# ------------------------------------------------------------------------------
scenario_15() {
  local work="$TMPDIR_BASE/s15" out
  create_stack_repo "$work"
  export MOCK_DOCKER_LOG="$work/docker.log"
  : > "$MOCK_DOCKER_LOG"
  git clone -q "file://$work/remote.git" "$work/opt"
  echo "# x" >> "$work/seed/homepage/docker-compose.yml"
  commit_all "$work/seed" "x"
  git -C "$work/seed" push -q origin main

  export LOCK_FILE="$work/lock"
  ( exec 9> "$LOCK_FILE"; flock 9; sleep 3; echo "OUTRO DEPLOY TERMINOU" >> "$MOCK_DOCKER_LOG" ) &
  sleep 0.5
  REPO_URL="file://$work/remote.git" STACK_DIR="$work/opt" bash "$DEPLOY_STACK" &
  REPO_URL="file://$work/remote.git" APP_DIR="$work/app" bash "$DEPLOY_APP"
  wait
  assert_eq "OUTRO DEPLOY TERMINOU" "$(head -1 "$MOCK_DOCKER_LOG")" "S15 both wait for the lock"
  assert_eq "3" "$(wc -l < "$MOCK_DOCKER_LOG")" "S15 both run afterwards"

  ( exec 9> "$LOCK_FILE"; flock 9; sleep 3 ) &
  sleep 0.5
  : > "$MOCK_DOCKER_LOG"
  if out="$(LOCK_TIMEOUT=1 REPO_URL="file://$work/remote.git" STACK_DIR="$work/opt" bash "$DEPLOY_STACK" 2>&1)"; then
    fail "S15 should fail when the lock never frees"
  fi
  grep -q "another deploy" <<< "$out" || fail "S15 clear message, got: $out"
  assert_eq "" "$(cat "$MOCK_DOCKER_LOG")" "S15 nothing touched without the lock"
  wait
  unset LOCK_FILE
  pass "Scenario 15: deploys wait for each other"
}

scenario_1
scenario_2
scenario_3
scenario_4
scenario_5
scenario_6
scenario_7
scenario_8
scenario_9
scenario_10
scenario_11
scenario_12
scenario_13
scenario_14
scenario_15

if [[ "$FAILURES" -gt 0 ]]; then
  echo "Total failures: $FAILURES" >&2
  exit 1
fi
echo "ALL deploy tests passed."

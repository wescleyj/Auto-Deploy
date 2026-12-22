#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT_DIR/scripts/setup-repo.sh"

TMPDIR_BASE="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_BASE"' EXIT

pass() {
  echo "PASS: $1"
}

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

# 1. Missing arguments -> exit != 0 with usage message
out="$(bash "$SCRIPT" 2>&1)" && fail "Expected non-zero exit when called without args" || true
if ! grep -qi "usage\|uso" <<< "$out"; then
  fail "Expected usage message, got: $out"
fi
pass "Scenario 1: Fails with usage when missing args"

# 2. Non-existent SSH key file -> exit != 0 with clear error
out="$(bash "$SCRIPT" "wescleyj/demo" "example.com" "$TMPDIR_BASE/does_not_exist.key" 2>&1)" && fail "Expected non-zero exit for missing key" || true
if ! grep -qi "not found\|inexistente\|não encontrado" <<< "$out"; then
  fail "Expected missing-key message, got: $out"
fi
pass "Scenario 2: Fails clearly when SSH key file does not exist"

# 3. --dry-run with valid key -> exit 0, prints gh commands, does not leak key content
DUMMY_KEY="$TMPDIR_BASE/dummy.key"
printf 'SUPER_SECRET_KEY_MATERIAL_DO_NOT_PRINT\n' > "$DUMMY_KEY"
out="$(bash "$SCRIPT" "wescleyj/demo" "vps.example.com" "$DUMMY_KEY" --dry-run 2>&1)"
grep -Fq "gh secret set VPS_HOST" <<< "$out" || fail "Expected VPS_HOST command in dry-run output"
grep -Fq "gh secret set VPS_SSH_KEY" <<< "$out" || fail "Expected VPS_SSH_KEY command in dry-run output"
grep -Fq "gh secret set VPS_HOST_KEY" <<< "$out" || fail "Expected VPS_HOST_KEY command in dry-run output"
if grep -Fq "SUPER_SECRET_KEY_MATERIAL_DO_NOT_PRINT" <<< "$out"; then
  fail "Secret key content leaked in dry-run output!"
fi
pass "Scenario 3: --dry-run prints commands without leaking key material"

echo "ALL setup-repo tests passed."

#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<EOF
Usage: $0 <owner/repo> <vps_host> <ssh_key_path> [--dry-run]

Configures the VPS_HOST, VPS_SSH_KEY and VPS_HOST_KEY secrets on a GitHub repository using
gh CLI. The host key comes from your known_hosts, so connect to the VPS over SSH first.
SSH_PORT sets the port (default: 2222).
EOF
}

if [[ $# -lt 3 ]]; then
  usage >&2
  exit 1
fi

REPO="$1"
VPS_HOST="$2"
SSH_KEY_PATH="$3"
DRY_RUN="${4:-}"

if [[ ! -f "$SSH_KEY_PATH" ]]; then
  echo "Error: SSH key file not found: $SSH_KEY_PATH" >&2
  exit 1
fi

if [[ "$DRY_RUN" == "--dry-run" ]]; then
  echo "[dry-run] gh secret set VPS_HOST --repo \"$REPO\" --body \"<VPS_HOST>\""
  echo "[dry-run] gh secret set VPS_SSH_KEY --repo \"$REPO\" < \"$SSH_KEY_PATH\""
  echo "[dry-run] gh secret set VPS_HOST_KEY --repo \"$REPO\" --body \"<ssh-ed25519 host key from known_hosts>\""
  exit 0
fi

command -v gh >/dev/null 2>&1 || {
  echo "Error: gh CLI is required. Install it from https://cli.github.com/" >&2
  exit 1
}

SSH_PORT="${SSH_PORT:-2222}"
[[ "$SSH_PORT" == 22 ]] && KNOWN_NAME="$VPS_HOST" || KNOWN_NAME="[$VPS_HOST]:$SSH_PORT"
VPS_HOST_KEY="$(ssh-keygen -F "$KNOWN_NAME" 2>/dev/null | awk '$2 == "ssh-ed25519" { print $2, $3; exit }' || true)"
if [[ -z "$VPS_HOST_KEY" ]]; then
  echo "Error: no ed25519 host key for $KNOWN_NAME in known_hosts. Connect to it over SSH once and check the fingerprint." >&2
  exit 1
fi

gh secret set VPS_HOST --repo "$REPO" --body "$VPS_HOST"
gh secret set VPS_SSH_KEY --repo "$REPO" < "$SSH_KEY_PATH"
gh secret set VPS_HOST_KEY --repo "$REPO" --body "$VPS_HOST_KEY"
echo "Secrets VPS_HOST, VPS_SSH_KEY and VPS_HOST_KEY configured on $REPO."

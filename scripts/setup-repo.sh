#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<EOF
Usage: $0 <owner/repo> <vps_host> <ssh_key_path> [--dry-run]

Configures VPS_HOST and VPS_SSH_KEY secrets on a GitHub repository using gh CLI.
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
  exit 0
fi

command -v gh >/dev/null 2>&1 || {
  echo "Error: gh CLI is required. Install it from https://cli.github.com/" >&2
  exit 1
}

gh secret set VPS_HOST --repo "$REPO" --body "$VPS_HOST"
gh secret set VPS_SSH_KEY --repo "$REPO" < "$SSH_KEY_PATH"
echo "Secrets VPS_HOST and VPS_SSH_KEY configured on $REPO."

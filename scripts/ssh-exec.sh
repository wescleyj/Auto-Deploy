#!/usr/bin/env bash
# Roda na VPS o script recebido pela entrada padrão. Só conecta se a chave do servidor for
# a esperada. Sem isso, quem interceptasse a conexão receberia o GITHUB_TOKEN do deploy.
set -euo pipefail

: "${VPS_HOST:?VPS_HOST is required}" "${VPS_SSH_KEY:?VPS_SSH_KEY is required}"
if [[ ! "${VPS_HOST_KEY:-}" =~ ^ssh-ed25519\ [A-Za-z0-9+/=]+$ ]]; then
  echo "ERROR: secret VPS_HOST_KEY is missing or is not in the form 'ssh-ed25519 AAAA...'." >&2
  exit 1
fi

DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
(umask 077; printf '%s\n' "$VPS_SSH_KEY" > "$DIR/key")
printf 'vps %s\n' "$VPS_HOST_KEY" > "$DIR/known_hosts"

ssh -F /dev/null -p "${SSH_PORT:-22}" -i "$DIR/key" \
  -o IdentitiesOnly=yes \
  -o BatchMode=yes \
  -o ConnectTimeout=20 \
  -o StrictHostKeyChecking=yes \
  -o HostKeyAlias=vps \
  -o HostKeyAlgorithms=ssh-ed25519 \
  -o UserKnownHostsFile="$DIR/known_hosts" \
  -o GlobalKnownHostsFile=/dev/null \
  "${SSH_USER:-ubuntu}@${VPS_HOST}" 'bash -s'

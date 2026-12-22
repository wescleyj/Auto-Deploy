#!/usr/bin/env bash
# Testa ssh-exec.sh contra um sshd real, local e sem root, numa porta alta.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SSHD="$(command -v sshd || echo /usr/sbin/sshd)"
[[ -x "$SSHD" ]] || { echo "SKIP: sshd não instalado"; exit 0; }
T="$(mktemp -d)"
trap 'kill "$PID" 2>/dev/null || true; rm -rf "$T"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

for k in host outra client; do ssh-keygen -q -t ed25519 -N '' -f "$T/$k"; done
export SSH_PORT=$((20000 + RANDOM % 20000)) SSH_USER VPS_HOST=localhost VPS_SSH_KEY
SSH_USER="$(id -un)"; VPS_SSH_KEY="$(cat "$T/client")"
printf 'Port %s\nListenAddress localhost\nHostKey %s\nAuthorizedKeysFile %s\nStrictModes no\nUsePAM no\nPidFile none\n' \
  "$SSH_PORT" "$T/host" "$T/client.pub" > "$T/sshd_config"
"$SSHD" -D -e -f "$T/sshd_config" 2> "$T/sshd.log" & PID=$!
sleep 1

run() { echo "echo rodou > '$T/marca'; echo saida" | bash "$ROOT_DIR/scripts/ssh-exec.sh" 2>&1; }
key() { cut -d' ' -f1,2 "$T/$1.pub"; }

out="$(VPS_HOST_KEY="$(key host)" run)" || fail "chave certa deveria conectar: $out $(cat "$T/sshd.log")"
[[ "$out" == saida && -f "$T/marca" ]] || fail "o script não rodou: $out"
echo "PASS: conecta e roda o script com a chave de host certa"

rm "$T/marca"
for v in "$(key outra)" "" "ssh-rsa AAAA" $'ssh-ed25519 AAAA\n* ssh-ed25519 BBBB'; do
  if VPS_HOST_KEY="$v" run > /dev/null; then fail "deveria recusar a chave de host '$v'"; fi
  [[ ! -f "$T/marca" ]] || fail "enviou o script mesmo com a chave '$v'"
done
echo "PASS: recusa chave errada, vazia ou malformada, sem enviar o script"

if (export VPS_HOST_KEY; VPS_HOST_KEY="$(key host)"; echo 'exit 7' | bash "$ROOT_DIR/scripts/ssh-exec.sh"); then fail "deveria devolver o erro remoto"; fi
echo "PASS: devolve o erro do script remoto"

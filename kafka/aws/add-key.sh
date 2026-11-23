#!/usr/bin/env bash
# Autoriza otra clave pública SSH en la instancia (tu clave de siempre, la de tu pareja de trabajo...).
#   ./add-key.sh ~/.ssh/id_ed25519.pub
# Después esa persona entra con:  ssh -i <su clave privada> ubuntu@<IP elástica>   (y su IP debe estar autorizada: ALLOWED_CIDRS / my-ip.sh)
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_env
PUB="${1:-}"; PUB="${PUB/#\~/$HOME}"
[ -f "$PUB" ] || { echo "Uso: ./add-key.sh <archivo .pub>"; exit 1; }
grep -q "PRIVATE KEY" "$PUB" && { echo "Ese archivo es una clave PRIVADA. Usa el .pub"; exit 1; }
KEY="$(cat "$PUB")"
ssh_ "grep -qxF '$KEY' ~/.ssh/authorized_keys || echo '$KEY' >> ~/.ssh/authorized_keys"
echo "Clave autorizada: $(cut -d' ' -f1,3 "$PUB")"

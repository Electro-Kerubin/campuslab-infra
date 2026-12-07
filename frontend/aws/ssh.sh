#!/usr/bin/env bash
# Entra por SSH a la instancia del frontend (usuario ubuntu, con sudo y grupo docker).
#   ./ssh.sh                       # sesión interactiva
#   ./ssh.sh 'docker logs campuslab-frontend --tail 50'
# Dentro: /opt/frontend (compose.yml, .env, deploy.sh, certs/). Si "Connection timed out": tu IP cambió -> ./my-ip.sh
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_env
if [ $# -eq 0 ]; then exec ssh -t "${SSH_OPTS[@]}" "ubuntu@$FRONTEND_HOST"; else exec ssh "${SSH_OPTS[@]}" "ubuntu@$FRONTEND_HOST" "$@"; fi

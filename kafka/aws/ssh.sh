#!/usr/bin/env bash
# Entra por SSH a la instancia de Kafka (usuario ubuntu, con sudo y grupo docker).
#
#   ./ssh.sh                                  # sesión interactiva
#   ./ssh.sh 'docker ps'                      # ejecuta un comando y vuelve
#   ./ssh.sh 'docker exec campuslab-kafka-1 bash /scripts/inspect.sh'
#   ./ssh.sh 'docker stop campuslab-kafka-2'  # simula la caída de un broker
#
# Dentro de la instancia: /opt/kafka (compose.yml, .env, scripts/), `docker logs campuslab-kafka-1`, `docker compose -f /opt/kafka/compose.yml ps`.
# Manual (Git Bash o PowerShell):  ssh -i ~/.campuslab-aws/campuslab-kafka.pem ubuntu@<IP elástica>
# Si "Connection timed out": tu IP cambió -> ./my-ip.sh
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_env
if [ $# -eq 0 ]; then
  exec ssh -t "${SSH_OPTS[@]}" "ubuntu@$KAFKA_HOST"
else
  exec ssh "${SSH_OPTS[@]}" "ubuntu@$KAFKA_HOST" "$@"
fi

#!/usr/bin/env bash
# Apaga la instancia de Kafka para no pagar cómputo (queda solo el disco y la IP elástica). Los datos se conservan.
#   ./stop.sh      y luego      ./start.sh
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
ID="$(instance_ids pending,running)"
[ -n "$ID" ] || { echo "La instancia ya está apagada o no existe."; exit 0; }
aws_ ec2 stop-instances --instance-ids $ID >/dev/null
echo "Apagando $ID ..."
aws_ ec2 wait instance-stopped --instance-ids $ID
echo "Apagada. Para volver a encenderla: ./start.sh"

#!/usr/bin/env bash
# Enciende la instancia del frontend. La IP elástica sigue asociada y el contenedor arranca solo (restart: unless-stopped).
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_env
ID="$(instance_ids stopped,stopping)"
if [ -n "$ID" ]; then
  aws_ ec2 start-instances --instance-ids $ID >/dev/null
  echo "Encendiendo $ID ..."
  aws_ ec2 wait instance-running --instance-ids $ID
fi
echo "Esperando a que responda..."
for _ in $(seq 1 40); do
  curl -ksf -o /dev/null -m 5 "https://$FRONTEND_HOST/" && break
  sleep 5
done
echo "Aplicación: https://$FRONTEND_HOST   ·   si no entra, tu IP cambió: ./my-ip.sh"

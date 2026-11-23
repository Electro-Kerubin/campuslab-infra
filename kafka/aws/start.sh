#!/usr/bin/env bash
# Enciende la instancia de Kafka. La IP elástica sigue asociada (la dirección que anuncian los brokers no cambia) y los
# contenedores arrancan solos (restart: unless-stopped). Tarda ~1-2 minutos en estar todo healthy.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_env
ID="$(instance_ids stopped,stopping)"
if [ -n "$ID" ]; then
  aws_ ec2 start-instances --instance-ids $ID >/dev/null
  echo "Encendiendo $ID ..."
  aws_ ec2 wait instance-running --instance-ids $ID
fi
echo "Esperando SSH y los 3 brokers..."
for _ in $(seq 1 60); do
  N="$(ssh_ "sudo docker ps --filter health=healthy --format '{{.Names}}' | grep -c 'campuslab-kafka-[123]'" 2>/dev/null || true)"
  [ "${N:-0}" -ge 3 ] && break
  sleep 5
done
echo "Brokers healthy: ${N:-0}/3   ·   Kafka UI: http://$KAFKA_HOST:8090   ·   si no entra, tu IP cambió: ./my-ip.sh"

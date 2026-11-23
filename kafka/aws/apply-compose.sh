#!/usr/bin/env bash
# Copia compose.yml y scripts/ a la instancia y ejecuta `docker compose up -d`. Sirve tanto al crear la instancia
# (lo invoca deploy-kafka.sh) como para actualizar una que ya existe, o para reaplicar tras cambiar la IP elástica.
#
#   ./apply-compose.sh
#
# El .env del servidor define KAFKA_ADVERTISED_HOST (la IP elástica): los brokers la anuncian a los clientes de fuera de AWS.
# Los volúmenes de datos se conservan: reaplicar no borra tópicos ni mensajes.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_env

echo "== Esperando a que la instancia acepte SSH y tenga Docker ($KAFKA_HOST)..."
for _ in $(seq 1 60); do
  ssh_ 'cloud-init status --wait >/dev/null 2>&1; command -v docker >/dev/null && sudo docker info >/dev/null 2>&1' 2>/dev/null && break
  sleep 5
done
ssh_ 'echo "SSH ok: $(hostname)"'

ssh_ 'sudo mkdir -p /opt/kafka && sudo chown -R ubuntu: /opt/kafka'
scp_ "$KAFKA_DIR/compose.yml" "ubuntu@$KAFKA_HOST:/opt/kafka/compose.yml"
scp_ -r "$KAFKA_DIR/scripts" "ubuntu@$KAFKA_HOST:/opt/kafka/"
ssh_ "echo 'KAFKA_ADVERTISED_HOST=$KAFKA_HOST' > /opt/kafka/.env && chmod 600 /opt/kafka/.env && chmod +x /opt/kafka/scripts/*.sh"

echo "== docker compose up -d"
ssh_ 'cd /opt/kafka && sudo docker compose up -d 2>&1 | tail -5'

echo "== Esperando a los 3 brokers (healthy)..."
for _ in $(seq 1 60); do
  N="$(ssh_ "sudo docker ps --filter health=healthy --format '{{.Names}}' | grep -c 'campuslab-kafka-[123]'" 2>/dev/null || true)"
  [ "${N:-0}" -ge 3 ] && break
  sleep 5
done
echo "Brokers healthy: ${N:-0}/3"

echo "== Esperando a kafka-init (crea los tópicos)..."
ssh_ 'timeout 300 sudo docker wait campuslab-kafka-init' || true
ssh_ 'sudo docker logs campuslab-kafka-init 2>&1 | grep -v WARNING | tail -6'

#!/usr/bin/env bash
# Crea o alinea la topología de tópicos de CampusLab (CONTEXT.md §9). Es idempotente y replicable:
#   - el tópico no existe            -> lo crea con sus particiones, réplicas y configuración
#   - ya existe                      -> alinea la configuración y agrega particiones si faltan (nunca borra ni reduce)
#
# Lo ejecuta el servicio kafka-init del compose al levantar el clúster. También se puede ejecutar a mano:
#   docker exec campuslab-kafka-1 bash /scripts/create-topics.sh
#   docker compose run --rm kafka-init
#
# Variables (con el valor para el clúster de 3 brokers por defecto):
#   BOOTSTRAP           brokers a los que conectarse
#   REPLICATION_FACTOR  réplicas de cada partición (usar 1 con un solo broker)
#   MIN_ISR             réplicas que deben confirmar una escritura con acks=all (nunca mayor que REPLICATION_FACTOR)
#
# La misma topología la expone el microservicio ms-campuslab-kafka-admin (POST /api/kafka/topics/provision, tabla en su
# application.yml) y la declaran las aplicaciones en su KafkaTopicConfig. Si cambia aquí, cambiarla en esos lugares.

set -euo pipefail

BOOTSTRAP="${BOOTSTRAP:-kafka1:29092,kafka2:29092,kafka3:29092}"
RF="${REPLICATION_FACTOR:-3}"
MIN_ISR="${MIN_ISR:-2}"
if (( MIN_ISR > RF )); then
  echo "MIN_ISR ($MIN_ISR) no puede superar REPLICATION_FACTOR ($RF): se usa $RF"
  MIN_ISR="$RF"
fi

DAY_MS=86400000

wait_for_cluster() {
  for attempt in $(seq 1 30); do
    if kafka-broker-api-versions --bootstrap-server "$BOOTSTRAP" > /dev/null 2>&1; then
      return 0
    fi
    echo "Esperando al clúster Kafka ($BOOTSTRAP)... intento $attempt/30"
    sleep 2
  done
  echo "ERROR: el clúster Kafka no responde en $BOOTSTRAP" >&2
  exit 1
}

# Un valor con comas (cleanup.policy=compact,delete) se escribe entre corchetes para kafka-configs
config_value() {
  case "$1" in *,*) echo "[$1]" ;; *) echo "$1" ;; esac
}

# ensure_topic <nombre> <particiones> <clave=valor>...
ensure_topic() {
  local name="$1" partitions="$2"; shift 2

  echo "==> $name  (particiones=$partitions, réplicas=$RF)"
  kafka-topics --bootstrap-server "$BOOTSTRAP" --create --if-not-exists \
    --topic "$name" --partitions "$partitions" --replication-factor "$RF"

  # Configuración: se fija siempre, así un tópico que ya existía queda alineado
  local pair key value
  for pair in "$@"; do
    key="${pair%%=*}"
    value="$(config_value "${pair#*=}")"
    kafka-configs --bootstrap-server "$BOOTSTRAP" --alter --entity-type topics --entity-name "$name" \
      --add-config "$key=$value" > /dev/null
    echo "    $key=$value"
  done

  # Particiones: solo se pueden aumentar
  local current
  current="$(kafka-topics --bootstrap-server "$BOOTSTRAP" --describe --topic "$name" \
    | grep -o 'PartitionCount: *[0-9]*' | grep -o '[0-9]*$' | head -1)"
  if [[ -n "$current" ]] && (( current < partitions )); then
    echo "    particiones: $current -> $partitions"
    kafka-topics --bootstrap-server "$BOOTSTRAP" --alter --topic "$name" --partitions "$partitions"
  elif [[ -n "$current" ]] && (( current > partitions )); then
    echo "    AVISO: tiene $current particiones y se piden $partitions; Kafka no permite reducirlas"
  fi
}

wait_for_cluster

# Fuente de verdad de los eventos de reserva. Alimenta reportería (report-group) y auditoría (audit-group).
# 7 días: permite sumar un consumidor nuevo o reprocesar una semana de eventos.
ensure_topic bookings.events 3 \
  cleanup.policy=delete \
  retention.ms=$((7 * DAY_MS)) \
  min.insync.replicas="$MIN_ISR"

# Resumen del timeline de cada reserva (clave = bookingId). Tópico de ESTADO: compact conserva solo el último mensaje
# de cada clave; delete además descarta lo que pase de 30 días. La compactación solo actúa sobre segmentos cerrados:
# segmentos de 1 día y umbral bajo para que ocurra pronto.
ensure_topic audit.timeline 3 \
  cleanup.policy=compact,delete \
  retention.ms=$((30 * DAY_MS)) \
  min.insync.replicas="$MIN_ISR" \
  min.cleanable.dirty.ratio=0.1 \
  segment.ms=$DAY_MS \
  delete.retention.ms=$DAY_MS

# Mensajes que un consumidor no pudo procesar tras agotar los reintentos. 14 días para analizar y reprocesar.
ensure_topic bookings.events.DLT 3 \
  cleanup.policy=delete \
  retention.ms=$((14 * DAY_MS)) \
  min.insync.replicas="$MIN_ISR"

ensure_topic audit.timeline.DLT 3 \
  cleanup.policy=delete \
  retention.ms=$((14 * DAY_MS)) \
  min.insync.replicas="$MIN_ISR"

echo
echo "Topología lista:"
kafka-topics --bootstrap-server "$BOOTSTRAP" --describe \
  | grep -E "^Topic: (bookings|audit)\.(events|timeline)(\.DLT)?\s" || true

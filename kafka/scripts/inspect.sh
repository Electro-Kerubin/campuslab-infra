#!/usr/bin/env bash
# Foto del estado del clúster: brokers, tópicos del proyecto, particiones con problemas y lag de los consumer groups.
#   docker exec campuslab-kafka-1 bash /scripts/inspect.sh

set -uo pipefail

BOOTSTRAP="${BOOTSTRAP:-kafka1:29092,kafka2:29092,kafka3:29092}"

echo "=== Brokers ==============================================================="
kafka-broker-api-versions --bootstrap-server "$BOOTSTRAP" 2>/dev/null | grep -E "^\S+:[0-9]+ \(id: " | sed 's/ -> (//' || echo "(sin respuesta)"

echo
echo "=== Tópicos del proyecto (particiones, réplicas, ISR) ====================="
for topic in bookings.events audit.timeline bookings.events.DLT audit.timeline.DLT; do
  kafka-topics --bootstrap-server "$BOOTSTRAP" --describe --topic "$topic" 2>/dev/null || echo "$topic: NO EXISTE (ejecutar create-topics.sh)"
done

echo
echo "=== Particiones con réplicas fuera de sincronía (debe salir vacío) ========"
kafka-topics --bootstrap-server "$BOOTSTRAP" --describe --under-replicated-partitions 2>/dev/null

echo
echo "=== Particiones por debajo de min.insync.replicas (debe salir vacío) ======"
kafka-topics --bootstrap-server "$BOOTSTRAP" --describe --under-min-isr-partitions 2>/dev/null

echo
echo "=== Consumer groups y lag ================================================="
kafka-consumer-groups --bootstrap-server "$BOOTSTRAP" --describe --all-groups 2>/dev/null || echo "(sin grupos)"

echo
echo "=== Mensajes fallidos en las DLT (offset final de cada partición) ========="
for topic in bookings.events.DLT audit.timeline.DLT; do
  kafka-get-offsets --bootstrap-server "$BOOTSTRAP" --topic "$topic" 2>/dev/null || true
done

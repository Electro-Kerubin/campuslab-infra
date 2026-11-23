#!/usr/bin/env bash
# Prueba de carga del productor y efecto del tuning (batch.size, linger.ms, compresión).
# Mismo experimento que la guía 3.3.2, pero con las herramientas de Kafka en vez de un controlador de prueba:
#   1) envía N mensajes con la configuración POR DEFECTO del productor
#   2) envía N mensajes con la configuración AJUSTADA que usan los microservicios (spring.kafka.producer)
#   3) deja el tópico de prueba con mensajes para ver el lag de un consumer group lento y la retención
#
#   docker exec campuslab-kafka-1 bash /scripts/load-test.sh            # 200.000 mensajes de 200 bytes
#   docker exec campuslab-kafka-1 bash /scripts/load-test.sh 1000000 500
#   docker exec campuslab-kafka-1 bash /scripts/load-test.sh clean      # borra el tópico de prueba
#
# Variables: BOOTSTRAP, REPLICATION_FACTOR (3), MIN_ISR (2), TOPIC (load-test)

set -euo pipefail

BOOTSTRAP="${BOOTSTRAP:-kafka1:29092,kafka2:29092,kafka3:29092}"
RF="${REPLICATION_FACTOR:-3}"
MIN_ISR="${MIN_ISR:-2}"
TOPIC="${TOPIC:-load-test}"

if [[ "${1:-}" == "clean" ]]; then
  kafka-topics --bootstrap-server "$BOOTSTRAP" --delete --topic "$TOPIC" --if-exists
  exit 0
fi

RECORDS="${1:-200000}"
SIZE="${2:-200}"

echo "Tópico de prueba '$TOPIC': 3 particiones, $RF réplicas, retención agresiva (5 min / 50 MB por partición)"
kafka-topics --bootstrap-server "$BOOTSTRAP" --create --if-not-exists --topic "$TOPIC" \
  --partitions 3 --replication-factor "$RF" \
  --config min.insync.replicas="$MIN_ISR" --config retention.ms=300000 --config retention.bytes=52428800 \
  --config segment.ms=60000

echo
echo "=== 1) Configuración POR DEFECTO (batch.size=16 KB, linger.ms=0, sin compresión) ==="
kafka-producer-perf-test --topic "$TOPIC" --num-records "$RECORDS" --record-size "$SIZE" --throughput -1 \
  --producer-props bootstrap.servers="$BOOTSTRAP" acks=all

echo
echo "=== 2) Configuración AJUSTADA (batch.size=32 KB, linger.ms=20, compresión snappy, idempotencia) ==="
kafka-producer-perf-test --topic "$TOPIC" --num-records "$RECORDS" --record-size "$SIZE" --throughput -1 \
  --producer-props bootstrap.servers="$BOOTSTRAP" acks=all enable.idempotence=true \
  batch.size=32768 linger.ms=20 compression.type=snappy

echo
echo "Cada corrida imprime: mensajes enviados, throughput (records/sec, MB/sec) y latencia (avg, max, p50, p95, p99)."
echo "El tuning reduce los viajes de red (más mensajes por envío) a cambio de unos ms de latencia."
echo
echo "Siguientes pasos:"
echo "  - Lag: arrancar un consumidor lento y mirar 'groups.sh describe <grupo>' (columna LAG) o Kafka UI > Consumers."
echo "    kafka-consumer-perf-test --bootstrap-server $BOOTSTRAP --topic $TOPIC --group lento --messages $RECORDS --timeout 5000"
echo "  - Retención: esperar 5 minutos y ver 'topics.sh describe $TOPIC': los segmentos viejos desaparecen aunque nadie los leyó."
echo "  - Limpiar: load-test.sh clean"

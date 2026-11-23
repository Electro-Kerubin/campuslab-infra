#!/usr/bin/env bash
# Comprueba que el Kafka de AWS funciona: SSH, contenedores, puertos, Kafka UI, tópicos con RF 3 e ida y vuelta de un mensaje.
#   ./verify.sh        ->  termina en "RESULTADO: todo correcto" (exit 0) o lista lo que falló (exit 1)
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_env

FAIL=0
ok()   { echo "  ✔ $*"; }
fail() { echo "  ✘ $*"; FAIL=1; }

echo "== SSH y contenedores ($KAFKA_HOST)"
if PS="$(ssh_ "sudo docker ps -a --format '{{.Names}}|{{.Status}}'" 2>/dev/null)"; then
  ok "ssh a ubuntu@$KAFKA_HOST"
  echo "$PS" | sed 's/^/      /'
  [ "$(echo "$PS" | grep -c 'campuslab-zookeeper-.|Up')" -eq 3 ] && ok "3 Zookeeper en ejecución" || fail "faltan Zookeeper"
  [ "$(echo "$PS" | grep -c 'campuslab-kafka-.|Up.*healthy')" -eq 3 ] && ok "3 brokers healthy" || fail "faltan brokers sanos"
  echo "$PS" | grep -q 'campuslab-kafka-ui|Up' && ok "Kafka UI en ejecución" || fail "Kafka UI caído"
  echo "$PS" | grep -q 'campuslab-kafka-init|Exited (0)' && ok "kafka-init terminó bien (exit 0)" || fail "kafka-init no terminó bien"
else
  fail "no hay SSH a $KAFKA_HOST (¿cambió tu IP? ./my-ip.sh; ¿está encendida? ./start.sh)"
fi

echo "== Puertos desde tu PC"
for p in 22 9092 9093 9094 8090; do
  (exec 3<>/dev/tcp/"$KAFKA_HOST"/"$p") 2>/dev/null && ok "puerto $p abierto" || fail "puerto $p cerrado"
done
echo "== Puertos que NO deben estar abiertos (Zookeeper)"
(exec 3<>/dev/tcp/"$KAFKA_HOST"/2181) 2>/dev/null && fail "el 2181 (Zookeeper) responde desde fuera" || ok "2181 cerrado"

echo "== Kafka UI"
CODE="$(curl -s -o /dev/null -m 10 -w '%{http_code}' "http://$KAFKA_HOST:8090/")"
[ "$CODE" = "200" ] && ok "http://$KAFKA_HOST:8090 responde 200" || fail "Kafka UI responde $CODE"
curl -s -m 10 "http://$KAFKA_HOST:8090/api/clusters" | grep -q '"brokerCount":3' && ok "Kafka UI ve 3 brokers" || fail "Kafka UI no ve 3 brokers"

echo "== Tópicos del proyecto (RF 3, min.insync 2)"
T="$(ssh_ 'sudo docker exec campuslab-kafka-1 bash /scripts/inspect.sh 2>&1' 2>/dev/null)"
for t in bookings.events audit.timeline bookings.events.DLT audit.timeline.DLT; do
  echo "$T" | grep -E "^Topic: $t[[:space:]]" | grep -q 'PartitionCount: 3.*ReplicationFactor: 3.*min.insync.replicas=2' \
    && ok "$t: 3 particiones, RF 3, min.insync=2" || fail "$t no está como se espera"
done
echo "$T" | grep -E "^Topic: audit.timeline[[:space:]]" | grep -q 'cleanup.policy=compact,delete' && ok "audit.timeline: compact,delete" || fail "audit.timeline sin compact,delete"

echo "== Ida y vuelta de un mensaje DESDE TU PC por la dirección pública anunciada (lo que ven los microservicios)"
# Un contenedor local con las herramientas de Kafka se conecta como lo haría una app: bootstrap por la IP elástica y luego
# habla con el broker líder de cada partición usando la dirección que ese broker anuncia (KAFKA_ADVERTISED_HOST).
MSG="verify-$(date +%s)"
BS="$KAFKA_HOST:9092,$KAFKA_HOST:9093,$KAFKA_HOST:9094"
if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
  TOOLS=(docker run --rm -i confluentinc/cp-kafka:7.5.0)
  if "${TOOLS[@]}" bash -c "echo $MSG | kafka-console-producer --bootstrap-server $BS --topic bookings.events.DLT --producer-property acks=all" >/dev/null 2>&1      && "${TOOLS[@]}" kafka-console-consumer --bootstrap-server "$BS" --topic bookings.events.DLT --from-beginning --timeout-ms 20000 2>/dev/null | grep -q "$MSG"; then
    ok "publicado (acks=all) y leído desde tu PC usando $KAFKA_HOST"
  else
    fail "no se pudo producir/consumir desde tu PC (¿KAFKA_ADVERTISED_HOST incorrecto o el SG no deja entrar a tu IP? ./my-ip.sh)"
  fi
else
  echo "  - Docker local no disponible: se omite la ida y vuelta desde tu PC"
fi

echo
[ "$FAIL" -eq 0 ] && echo "RESULTADO: todo correcto" || { echo "RESULTADO: hay fallos (ver ✘)"; exit 1; }

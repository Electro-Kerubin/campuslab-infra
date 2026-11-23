#!/usr/bin/env bash
# El flujo completo de la Entrega 3, contra Kafka (EC2) y PostgreSQL (RDS) reales:
#
#   catalog (crea laboratorio y equipo) -> bookings (crea una reserva y la lleva de SOLICITADA a DEVUELTA)
#     -> Kafka bookings.events --> audit (guarda cada hecho) --> Kafka audit.timeline --> report (KPI de tiempo de ciclo)
#     -> un mensaje inválido acaba en bookings.events.DLT
#
# Requiere ./start-all.sh. Termina con "RESULTADO: todo correcto" (exit 0) o lista lo que falló (exit 1).
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

FAIL=0
ok()   { echo "  ✔ $*"; }
fail() { echo "  ✘ $*"; FAIL=1; }
step() { echo; echo "== $*"; }

TOKEN="$(admin_token)" || { echo "No hay token: ejecuta ./start-all.sh"; exit 1; }
AUTH=(-H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json")
api()  { curl -s -m 20 "${AUTH[@]}" "$@"; }                      # api <curl args>   -> cuerpo
code() { curl -s -m 20 -o /dev/null -w '%{http_code}' "${AUTH[@]}" "$@"; }
jget() { python -c "import sys,json; d=json.load(sys.stdin); print(eval(sys.argv[1]))" "$1" 2>/dev/null; }   # jget 'd["id"]' < json

# OJO: los cuerpos JSON van en ASCII (curl de Windows pasa los argumentos en Latin-1 y un acento rompe el UTF-8 del JSON)

# Espera hasta que un comando tenga éxito (los consumidores procesan de forma asíncrona)
eventually() { local secs="$1"; shift; for _ in $(seq 1 "$secs"); do "$@" >/dev/null 2>&1 && return 0; sleep 1; done; return 1; }

STAMP="$(date +%H%M%S)"

step "1) Catálogo: laboratorio y equipo (ms-catalog -> RDS catalog)"
LAB="$(api -X POST localhost:8082/api/catalog/labs -d "{\"name\":\"Lab Demo $STAMP\",\"location\":\"Edificio A\",\"capacity\":30}")"
LAB_ID="$(echo "$LAB" | jget 'd["id"]')"
CAT_ID="$(api localhost:8082/api/catalog/categories | jget '[c["id"] for c in d if c["name"].startswith("Equipos")][0]')"
RES="$(api -X POST localhost:8082/api/catalog/resources -d "{\"labId\":$LAB_ID,\"categoryId\":$CAT_ID,\"name\":\"Osciloscopio Demo $STAMP\",\"resourceType\":\"EQUIPO\",\"quantityTotal\":5,\"equipment\":{\"brand\":\"Rigol\",\"model\":\"DS1054Z\",\"serialNumber\":\"DEMO-$STAMP\"}}")"
RES_ID="$(echo "$RES" | jget 'd["id"]')"
[ -n "$LAB_ID" ] && [ -n "$RES_ID" ] && ok "laboratorio $LAB_ID y equipo $RES_ID creados" || { fail "no se pudo crear el catálogo: $RES"; exit 1; }

step "2) Reserva: SOLICITADA -> APROBADA -> EN_PREPARACION -> EN_USO -> DEVUELTA (ms-bookings -> RDS bookings)"
B="$(api -X POST localhost:8081/api/bookings -d "{\"resourceId\":$RES_ID,\"studentEmail\":\"alumno.demo@duocuc.cl\",\"purpose\":\"Demostracion Entrega 3\",\"startTime\":\"2026-12-01T10:00:00\",\"endTime\":\"2026-12-01T12:00:00\"}")"
BID="$(echo "$B" | jget 'd["id"]')"
[ -n "$BID" ] && ok "reserva $BID creada (SOLICITADA)" || { fail "no se pudo crear la reserva: $B"; exit 1; }
for st in APROBADA EN_PREPARACION EN_USO DEVUELTA; do
  sleep 2     # separa los hechos en el tiempo: el tiempo de ciclo se calcula entre el primero y el último
  C="$(code -X PUT "localhost:8081/api/bookings/$BID/status" -d "{\"status\":\"$st\"}")"
  [ "$C" = "200" ] && ok "-> $st" || fail "-> $st respondió HTTP $C"
done

step "3) Kafka: los eventos de la reserva en bookings.events (clave = bookingId, misma partición, en orden)"
ev_ok() {
  api "localhost:8087/api/kafka/topics/bookings.events/messages?limit=100" \
    | python -c "
import sys,json
m=[x for x in json.load(sys.stdin) if x['key']=='$BID']
st=[json.loads(x['value'])['payload']['status'] for x in sorted(m,key=lambda x:x['offset'])]
assert st==['SOLICITADA','APROBADA','EN_PREPARACION','EN_USO','DEVUELTA'], st
assert len({x['partition'] for x in m})==1
assert all(x['headers'].get('traceId') for x in m)
print('partición',m[0]['partition'],'estados',st)"
}
OUT="$(ev_ok 2>&1)" && ok "5 eventos en orden y en una sola partición ($OUT)" || fail "bookings.events no tiene los 5 eventos esperados: $OUT"

step "4) audit: cada hecho quedó registrado con quién, cuándo y desde dónde (RDS audit)"
audit_ok() {
  api "localhost:8086/api/audit/bookings/$BID/events" | python -c "
import sys,json
e=json.load(sys.stdin)
assert [x['type'] for x in e]==['BOOKING_CREATED','BOOKING_APPROVED','BOOKING_PREP_STARTED','BOOKING_IN_USE','BOOKING_RETURNED'], [x['type'] for x in e]
assert all(x['actorEmail']=='admin.demo@duocuc.cl' and x['actorRole']=='ADMIN' for x in e)
print(len(e),'hechos, actor',e[0]['actorEmail'])"
}
eventually 40 audit_ok && ok "timeline de audit: $(audit_ok 2>&1)" || fail "audit no registró los 5 hechos: $(audit_ok 2>&1 | tail -1)"

step "5) Kafka: audit.timeline (tópico compactado) con el resumen de la reserva"
tl_ok() {
  api "localhost:8087/api/kafka/topics/audit.timeline/messages?limit=100" | python -c "
import sys,json
m=[x for x in json.load(sys.stdin) if x['key']=='$BID']
last=max(m,key=lambda x:x['offset'])
p=json.loads(last['value'])['payload']
assert p['lastStatus']=='DEVUELTA' and p['eventCount']==5, p
print('último resumen: estado',p['lastStatus'],'hechos',p['eventCount'])"
}
eventually 40 tl_ok && ok "$(tl_ok 2>&1)" || fail "audit.timeline sin el resumen final: $(tl_ok 2>&1 | tail -1)"

step "6) report: KPI de tiempo de ciclo calculado desde audit.timeline (RDS report)"
cy_ok() {
  api "localhost:8083/api/report/cycle-time?range=last24h" | python -c "
import sys,json
k=json.load(sys.stdin)
assert k['returned']>=1 and k['avgCycleMinutes'] is not None, k
print('devueltas',k['returned'],'promedio',k['avgCycleMinutes'],'min')"
}
eventually 40 cy_ok && ok "$(cy_ok 2>&1)" || fail "report sin el tiempo de ciclo: $(cy_ok 2>&1 | tail -1)"
H="$(api "localhost:8083/api/report/kpis?range=last24h")"
echo "$H" | python -c "import sys,json; d=json.load(sys.stdin); assert sum(x['bookingsCount'] for x in d)>=1" 2>/dev/null \
  && ok "reservas por hora (desde bookings.events): $(echo "$H" | jget 'sum(x["bookingsCount"] for x in d)') solicitud(es) en las últimas 24 h" || fail "report sin reservas por hora"

step "7) Consumer groups: los tres al día (lag 0)"
for g in audit-group report-group report-timeline-group; do
  lag_ok() { api "localhost:8087/api/kafka/consumer-groups/$g" | python -c "import sys,json; d=json.load(sys.stdin); assert d['totalLag']==0 and d['members'], d; print(d['state'],'miembros',len(d['members']),'lag',d['totalLag'])"; }
  eventually 40 lag_ok && ok "$g: $(lag_ok 2>&1)" || fail "$g con lag o sin miembros: $(lag_ok 2>&1 | tail -1)"
done

step "8) Un mensaje inválido en bookings.events va a bookings.events.DLT sin frenar a nadie"
BAD="{esto no es json $STAMP"
if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
  docker run --rm -i confluentinc/cp-kafka:7.5.0 bash -c "echo '$BAD' | kafka-console-producer --bootstrap-server $KAFKA_BOOTSTRAP_SERVERS --topic bookings.events --producer-property acks=all" >/dev/null 2>&1 \
    && ok "mensaje inválido publicado desde tu PC" || fail "no se pudo publicar el mensaje inválido"
  dlt_ok() {
    api "localhost:8087/api/kafka/topics/bookings.events.DLT/messages?limit=100" | python -c "
import sys,json
m=[x for x in json.load(sys.stdin) if '$STAMP' in (x['value'] or '')]
assert len(m)>=2, len(m)   # lo rechazan los dos consumidores (audit-group y report-group): una copia cada uno
h=m[0]['headers']
assert h['kafka_dlt-original-topic']=='bookings.events', h
print(len(m),'copias en la DLT; causa:',h['kafka_dlt-exception-message'][:60])"
  }
  eventually 60 dlt_ok && ok "$(dlt_ok 2>&1)" || fail "el mensaje no llegó a la DLT: $(dlt_ok 2>&1 | tail -1)"
else
  echo "  - Docker local no disponible: se omite este paso"
fi

step "9) Los cuatro tópicos y su configuración, vistos por el administrador"
api localhost:8087/api/kafka/topics | python -c "
import sys,json
t={x['name']:x for x in json.load(sys.stdin)}
for n in ['bookings.events','audit.timeline','bookings.events.DLT','audit.timeline.DLT']:
    assert t[n]['partitions']==3 and t[n]['replicationFactor']==3, t[n]
print('4 tópicos con 3 particiones y RF 3')" 2>&1 | sed 's/^/  ✔ /'
PR="$(api -X POST localhost:8087/api/kafka/topics/provision)"
echo "$PR" | python -c "import sys,json; d=json.load(sys.stdin); assert d['brokers']==3 and d['created']==0 and d['unchanged']==4 and d['updated']==0, d" 2>/dev/null \
  && ok "provision idempotente: brokers=3 created=0 updated=0 unchanged=4" || fail "provision inesperado: $PR"

echo
if [ "$FAIL" -eq 0 ]; then echo "RESULTADO: todo correcto"; else echo "RESULTADO: hay fallos (ver ✘)"; exit 1; fi

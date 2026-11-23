#!/usr/bin/env bash
# Consumer groups desde la línea de comandos: listar, ver estado/miembros/lag, reiniciar offsets y eliminar. Es el
# equivalente por script de los endpoints /api/kafka/consumer-groups del microservicio ms-campuslab-kafka-admin.
#
# Se ejecuta dentro de un broker (ya trae las herramientas de Kafka):
#   docker exec campuslab-kafka-1 bash /scripts/groups.sh <comando> ...
#
# Comandos:
#   list                                    lista los grupos
#   describe <grupo>                        offset confirmado, último offset y LAG por partición
#   members <grupo>                         consumidores conectados y particiones asignadas
#   state <grupo>                           estado (Stable, Empty, PreparingRebalance...) y coordinador
#   lag                                     lag de TODOS los grupos
#   reset <grupo> <tópico> <destino> [--execute]
#                                           destino: earliest | latest | offset=N | datetime=2026-11-20T00:00:00.000
#                                           sin --execute solo MUESTRA lo que cambiaría (simulación)
#                                           el grupo debe estar sin consumidores (estado Empty)
#   delete <grupo>                          elimina el grupo y sus offsets (debe estar sin consumidores)
#
# Los grupos del proyecto: audit-group (bookings.events), report-group (bookings.events) y
# report-timeline-group (audit.timeline).
#
# Lag = último offset del tópico - offset confirmado por el grupo.
#   ~0 .......... el grupo va al día (tiempo real)
#   creciente ... el productor es más rápido que los consumidores: agregar instancias (hasta el nº de particiones)
#   alto y fijo . los consumidores están caídos o atascados

set -euo pipefail

BOOTSTRAP="${BOOTSTRAP:-kafka1:29092,kafka2:29092,kafka3:29092}"

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' ; exit "${1:-1}"; }

cmd="${1:-}"; shift || true

case "$cmd" in
  list)
    kafka-consumer-groups --bootstrap-server "$BOOTSTRAP" --list
    ;;

  describe)
    [[ $# -eq 1 ]] || usage
    kafka-consumer-groups --bootstrap-server "$BOOTSTRAP" --describe --group "$1"
    ;;

  members)
    [[ $# -eq 1 ]] || usage
    kafka-consumer-groups --bootstrap-server "$BOOTSTRAP" --describe --group "$1" --members --verbose
    ;;

  state)
    [[ $# -eq 1 ]] || usage
    kafka-consumer-groups --bootstrap-server "$BOOTSTRAP" --describe --group "$1" --state
    ;;

  lag)
    kafka-consumer-groups --bootstrap-server "$BOOTSTRAP" --describe --all-groups
    ;;

  reset)
    [[ $# -ge 3 ]] || usage
    group="$1"; topic="$2"; target="$3"; mode="--dry-run"
    [[ "${4:-}" == "--execute" ]] && mode="--execute"
    case "$target" in
      earliest)    option=(--to-earliest) ;;
      latest)      option=(--to-latest) ;;
      offset=*)    option=(--to-offset "${target#offset=}") ;;
      datetime=*)  option=(--to-datetime "${target#datetime=}") ;;
      *) echo "Destino desconocido: $target" >&2; usage ;;
    esac
    kafka-consumer-groups --bootstrap-server "$BOOTSTRAP" --group "$group" --topic "$topic" \
      --reset-offsets "${option[@]}" "$mode"
    [[ "$mode" == "--dry-run" ]] && echo "(simulación: agrega --execute para aplicar el cambio)"
    ;;

  delete)
    [[ $# -eq 1 ]] || usage
    kafka-consumer-groups --bootstrap-server "$BOOTSTRAP" --delete --group "$1"
    ;;

  -h|--help|help|"") usage 0 ;;
  *) echo "Comando desconocido: $cmd" >&2; usage ;;
esac

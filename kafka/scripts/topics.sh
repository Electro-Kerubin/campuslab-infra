#!/usr/bin/env bash
# Administración de tópicos desde la línea de comandos: listar, describir, crear, modificar configuración,
# aumentar particiones y eliminar. Es el equivalente por script de los endpoints /api/kafka/topics del
# microservicio ms-campuslab-kafka-admin.
#
# Se ejecuta dentro de un broker (ya trae las herramientas de Kafka):
#   docker exec campuslab-kafka-1 bash /scripts/topics.sh <comando> ...
#
# Comandos:
#   list                                      lista los tópicos
#   describe <tópico>                         particiones (líder, réplicas, ISR) y configuración
#   create <tópico> [particiones] [réplicas] [clave=valor ...]
#                                             crea un tópico (por defecto 3 particiones, 3 réplicas)
#   alter <tópico> <clave=valor> ...          modifica la configuración (retention.ms, cleanup.policy, ...)
#   reset <tópico> <clave> ...                devuelve claves de configuración a su valor por defecto
#   partitions <tópico> <n>                   aumenta las particiones a n (Kafka no permite reducirlas)
#   delete <tópico>                           elimina el tópico y sus mensajes
#
# Ejemplos:
#   topics.sh create pruebas 3 3 retention.ms=3600000 cleanup.policy=delete
#   topics.sh alter bookings.events retention.ms=259200000     # retención a 3 días
#   topics.sh alter audit.timeline cleanup.policy=compact,delete
#   topics.sh partitions pruebas 6

set -euo pipefail

BOOTSTRAP="${BOOTSTRAP:-kafka1:29092,kafka2:29092,kafka3:29092}"

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' ; exit "${1:-1}"; }

# Un valor con comas (cleanup.policy=compact,delete) se escribe entre corchetes para kafka-configs
config_value() { case "$1" in *,*) echo "[$1]" ;; *) echo "$1" ;; esac; }

cmd="${1:-}"; shift || true

case "$cmd" in
  list)
    kafka-topics --bootstrap-server "$BOOTSTRAP" --list
    ;;

  describe)
    [[ $# -ge 1 ]] || usage
    kafka-topics --bootstrap-server "$BOOTSTRAP" --describe --topic "$1"
    echo "--- configuración propia del tópico ---"
    kafka-configs --bootstrap-server "$BOOTSTRAP" --describe --entity-type topics --entity-name "$1"
    ;;

  create)
    [[ $# -ge 1 ]] || usage
    name="$1"; partitions="${2:-3}"; rf="${3:-3}"; shift $(( $# < 3 ? $# : 3 ))
    kafka-topics --bootstrap-server "$BOOTSTRAP" --create --topic "$name" --partitions "$partitions" --replication-factor "$rf"
    for pair in "$@"; do
      kafka-configs --bootstrap-server "$BOOTSTRAP" --alter --entity-type topics --entity-name "$name" \
        --add-config "${pair%%=*}=$(config_value "${pair#*=}")"
    done
    kafka-topics --bootstrap-server "$BOOTSTRAP" --describe --topic "$name"
    ;;

  alter)
    [[ $# -ge 2 ]] || usage
    name="$1"; shift
    for pair in "$@"; do
      [[ "$pair" == *=* ]] || { echo "Se esperaba clave=valor y llegó '$pair'" >&2; exit 1; }
      kafka-configs --bootstrap-server "$BOOTSTRAP" --alter --entity-type topics --entity-name "$name" \
        --add-config "${pair%%=*}=$(config_value "${pair#*=}")"
    done
    kafka-configs --bootstrap-server "$BOOTSTRAP" --describe --entity-type topics --entity-name "$name"
    ;;

  reset)
    [[ $# -ge 2 ]] || usage
    name="$1"; shift
    for key in "$@"; do
      kafka-configs --bootstrap-server "$BOOTSTRAP" --alter --entity-type topics --entity-name "$name" --delete-config "$key"
    done
    kafka-configs --bootstrap-server "$BOOTSTRAP" --describe --entity-type topics --entity-name "$name"
    ;;

  partitions)
    [[ $# -eq 2 ]] || usage
    echo "AVISO: aumentar particiones cambia a qué partición va cada clave (hash(clave) % particiones)."
    kafka-topics --bootstrap-server "$BOOTSTRAP" --alter --topic "$1" --partitions "$2"
    kafka-topics --bootstrap-server "$BOOTSTRAP" --describe --topic "$1"
    ;;

  delete)
    [[ $# -eq 1 ]] || usage
    kafka-topics --bootstrap-server "$BOOTSTRAP" --delete --topic "$1"
    ;;

  -h|--help|help|"") usage 0 ;;
  *) echo "Comando desconocido: $cmd" >&2; usage ;;
esac

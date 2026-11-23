#!/usr/bin/env bash
# Levanta en tu PC los servicios de la demostración, conectados a Kafka (EC2) y a la base de datos (RDS) de AWS:
#   catalog 8082 · bookings 8081 · audit 8086 · report 8083 · kafka-admin 8087
# Compila el servicio si falta su jar (compílalos antes de la presentación para no esperar). Logs en ~/.campuslab-aws/demo-logs/.
#
#   ./start-all.sh        ./stop-demo.sh        ./run-demo-flow.sh
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck disable=SC2046
launch catalog 8082 /api/catalog/labs $(db_env catalog)

# bookings: Kafka (eventos) y, si el clúster de AWS está encendido, RabbitMQ (comandos). Sin RabbitMQ sigue funcionando (best-effort).
# shellcheck disable=SC2046
launch bookings 8081 /api/bookings $(db_env bookings) CATALOG_URL=http://localhost:8082 "${RABBIT_OPTS[@]}"

# shellcheck disable=SC2046
launch audit 8086 /api/audit/events $(db_env audit)

# report usa otras variables de conexión (DB_URL / DB_USER / DB_PASS)
launch report 8083 /api/report/cycle-time DB_URL="$REPORT_DB_URL" DB_USER="$REPORT_DB_USER" DB_PASS="$REPORT_DB_PASSWORD"

launch kafka-admin 8087 /v3/api-docs

echo
echo "Todo listo. Kafka UI: http://$KAFKA_HOST:8090  ·  Swagger kafka-admin: http://localhost:8087/swagger-ui.html"
echo "Token de demo (rol ADMIN): ./token.sh      Probar el flujo completo: ./run-demo-flow.sh"
[ "${#RABBIT_OPTS[@]}" -eq 0 ] && echo "(RabbitMQ de AWS apagado o sin credenciales: bookings omite los comandos por correo/PDF)"
exit 0

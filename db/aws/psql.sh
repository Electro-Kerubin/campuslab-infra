#!/usr/bin/env bash
# Abre psql contra la RDS de CampusLab (sin instalar PostgreSQL: usa un contenedor efímero).
#   ./psql.sh                      # como usuario maestro, base "postgres"
#   ./psql.sh audit                # como el usuario del servicio audit, en su base (audit_db)
#   ./psql.sh bookings -c '\dt'    # un comando y salir
# Si "Connection timed out": tu IP cambió -> ../../kafka/aws/my-ip.sh (actualiza también este security group)
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_env
if [ $# -ge 1 ] && [[ " ${SERVICES[*]} " == *" $1 "* ]]; then
  S="$1"; shift; SU="$(echo "$S" | tr a-z A-Z)"; PVAR="${SU}_DB_PASSWORD"
  exec docker run --rm -it -e PGPASSWORD="${!PVAR}" -e PGSSLMODE=require postgres:16-alpine \
    psql -h "$PG_HOST" -p "$PG_PORT" -U "$(db_user "$S")" -d "$(db_name "$S")" "$@"
else
  exec docker run --rm -it -e PGPASSWORD="$PG_MASTER_PASS" -e PGSSLMODE=require postgres:16-alpine \
    psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_MASTER_USER" -d postgres "$@"
fi

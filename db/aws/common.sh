#!/usr/bin/env bash
# Variables y funciones comunes de los scripts de db/aws. Se usa con `source common.sh`.
# Región us-east-2 (ver kafka/aws/common.sh). Secretos en ~/.campuslab-aws/postgres.env, FUERA del repositorio.

export MSYS_NO_PATHCONV=1

REGION="${REGION:-us-east-2}"
PROJECT="${PROJECT:-campuslab-db}"                 # identificador de la instancia RDS, del security group y del subnet group
DB_CLASS="${DB_CLASS:-db.t4g.micro}"
SECRETS_DIR="${SECRETS_DIR:-$HOME/.campuslab-aws}"
ENV_FILE="$SECRETS_DIR/postgres.env"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MASTER_USER="campuslab_admin"                      # "admin" es palabra reservada en RDS PostgreSQL

# Servicio -> base de datos y usuario (los nombres por defecto de cada application.yml)
SERVICES=(bookings catalog audit report)
db_name() { case "$1" in bookings) echo bookings_db;; catalog) echo catalog;; audit) echo audit_db;; report) echo campuslab_report_db;; esac; }
db_user() { echo "$1"; }

aws_() { aws --region "$REGION" "$@" | tr -d '\r'; }
my_ip() { curl -s https://checkip.amazonaws.com | tr -d '[:space:]'; }

load_env() {
  [ -f "$ENV_FILE" ] || { echo "Falta $ENV_FILE: primero ejecuta ./deploy-db.sh"; exit 1; }
  # shellcheck disable=SC1090
  source "$ENV_FILE"
}

# psql sin instalar nada: contenedor efímero (RDS PostgreSQL 15+ exige SSL por defecto -> sslmode=require)
psql_() { # usuario contraseña base [args de psql...]
  local user="$1" pass="$2" db="$3"; shift 3
  docker run --rm -i -e PGPASSWORD="$pass" -e PGSSLMODE=require postgres:16-alpine \
    psql -h "$PG_HOST" -p "${PG_PORT:-5432}" -U "$user" -d "$db" -v ON_ERROR_STOP=1 "$@"
}

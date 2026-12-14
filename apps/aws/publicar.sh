#!/usr/bin/env bash
# Compila los 8 microservicios, sube los jar y sus variables a la EC2 y (re)arranca los contenedores.
#   ./publicar.sh              # todo
#   SIN_COMPILAR=1 ./publicar.sh
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_env

PG="$SECRETS_DIR/postgres.env"; KAFKA="$SECRETS_DIR/kafka.env"; MQ="$SECRETS_DIR/rabbitmq.env"; MAIL="$SECRETS_DIR/mail.env"
node_ip() {
  aws_ ec2 describe-instances --filters "Name=tag:Name,Values=$1" "Name=instance-state-name,Values=running" \
    --query 'Reservations[].Instances[].PublicIpAddress' --output text
}
N1="$(node_ip campuslab-rabbitmq-1)"; N2="$(node_ip campuslab-rabbitmq-2)"
FRONTEND="$(val "$SECRETS_DIR/frontend.env" FRONTEND_HOST)"
[ -n "$N1" ] && [ -n "$N2" ] || { echo "No encuentro los dos nodos de RabbitMQ"; exit 1; }

# ---- jar ------------------------------------------------------------------------------------------
mkdir -p "$SECRETS_DIR/build"
for s in "${SERVICES[@]}"; do
  if [ -z "${SIN_COMPILAR:-}" ]; then echo "Compilando $s..."; (cd "$ROOT/ms-campuslab-$s" && mvn -q -B -DskipTests package); fi
  cp "$(ls "$ROOT/ms-campuslab-$s"/target/*.jar | head -1)" "$SECRETS_DIR/build/$s.jar"
done

# ---- variables (viajan por SSH y quedan solo en la instancia) ---------------------------------------
put() { ssh_ "umask 077; cat > /opt/apps/env/$1.env"; }
q() { printf "%s='%s'\n" "$1" "$2"; }
TENANT=7da49cdc-96c1-4342-bf8b-54142c0c27d8
{
  q TZ America/Santiago
  q JAVA_TOOL_OPTIONS "-Xms64m -Xmx384m -Duser.timezone=America/Santiago"
  q TENANT_ID $TENANT; q AZURE_TENANT_ID $TENANT; q AZURE_AD_TENANT_ID $TENANT
  q KAFKA_BOOTSTRAP_SERVERS "$(val "$KAFKA" KAFKA_BOOTSTRAP_SERVERS)"; q KAFKA_SERVERS "$(val "$KAFKA" KAFKA_BOOTSTRAP_SERVERS)"
  q RABBITMQ_ADDRESSES "$N1:5672,$N2:5672"; q SPRING_RABBITMQ_ADDRESSES "$N1:5672,$N2:5672"
  q RABBITMQ_HOST "$N1"
  q RABBITMQ_USER "$(val "$MQ" RABBITMQ_USER)"; q RABBITMQ_PASS "$(val "$MQ" RABBITMQ_PASS)"; q RABBITMQ_PASSWORD "$(val "$MQ" RABBITMQ_PASS)"
} | put common

db() {  # variables de base de datos de un servicio
  local k; k="$(echo "$1" | tr a-z A-Z)"
  q DB_HOST "$(val "$PG" PG_HOST)"; q DB_PORT "$(val "$PG" PG_PORT)"
  q DB_NAME "$(val "$PG" "${k}_DB_NAME")"; q DB_USER "$(val "$PG" "${k}_DB_USER")"; q DB_PASSWORD "$(val "$PG" "${k}_DB_PASSWORD")"
}
{ q SERVER_PORT 8082; db catalog; } | put catalog
{ q SERVER_PORT 8081; db bookings; } | put bookings
{ q SERVER_PORT 8086; db audit; } | put audit
{ q SERVER_PORT 8083; q DB_URL "$(val "$PG" REPORT_DB_URL)"; q DB_USER "$(val "$PG" REPORT_DB_USER)"; q DB_PASS "$(val "$PG" REPORT_DB_PASSWORD)"; } | put report
{
  q SERVER_PORT 8084; q FRONTEND_URL "https://$FRONTEND"
  q NOTIFY_IDEMPOTENCY_FILE /data/eventos-procesados.log
  # Correo: solo si mail.env tiene líneas sin comentar
  [ -f "$MAIL" ] && for k in MAIL_HOST MAIL_PORT MAIL_USERNAME MAIL_PASSWORD MAIL_FROM MAIL_ALLOWED_TO MAIL_ALERT_TO; do
    v="$(val "$MAIL" $k || true)"; [ -n "$v" ] && q $k "$v"
  done || true
} | put notify
{ q SERVER_PORT 8085; q RABBITMQ_MGMT_URL "http://$N1:15672"; } | put mq-admin
{ q SERVER_PORT 8087; } | put kafka-admin
# El BFF no registra en DEBUG: sus clientes HTTP escribirían los tokens de acceso en el log
{ q SERVER_PORT 8080; q CAMPUSLAB_CORS_ENABLED false; q LOGGING_LEVEL_ORG_CAMPUSLAB INFO
  q LOGGING_LEVEL_ORG_SPRINGFRAMEWORK_SECURITY INFO; q LOGGING_LEVEL_ORG_SPRINGFRAMEWORK_SECURITY_OAUTH2 INFO; } | put bff

# ---- subida y arranque ------------------------------------------------------------------------------
echo "Subiendo los jar..."
scp_ -C "$SECRETS_DIR"/build/*.jar "ubuntu@$APPS_HOST:/opt/apps/jars/"
scp_ "$HERE/../compose.yml" "ubuntu@$APPS_HOST:/opt/apps/compose.yml"
ssh_ "echo 'API_HOST=$API_HOST' > /opt/apps/.env && chmod 644 /opt/apps/jars/*.jar && cd /opt/apps && sudo docker compose up -d --force-recreate"
ssh_ 'sudo docker ps --format "{{.Names}}  {{.Status}}"'

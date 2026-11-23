#!/usr/bin/env bash
# Funciones comunes del kit de demostración en la nube. Se usa con `source lib.sh`.
#
# Los microservicios corren en TU PC y se conectan a la infraestructura de AWS:
#   Kafka  -> la EC2 de campuslab-infra/kafka/aws   (KAFKA_BOOTSTRAP_SERVERS en ~/.campuslab-aws/kafka.env)
#   BD     -> la RDS de campuslab-infra/db/aws      (PG_HOST y credenciales por servicio en ~/.campuslab-aws/postgres.env)
#   RabbitMQ (opcional) -> el clúster de campuslab-infra/mq/aws (rabbitmq.env); si no está, bookings sigue sin él (best-effort)
# Las credenciales NUNCA se imprimen ni se guardan en el repositorio.

DEMO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${ROOT:-$(cd "$DEMO_DIR/../../.." && pwd)}"          # carpeta que contiene ms-campuslab-* y campuslab-infra
SECRETS_DIR="${SECRETS_DIR:-$HOME/.campuslab-aws}"
LOGS="$SECRETS_DIR/demo-logs"
REGION="${REGION:-us-east-2}"
AUTH_JS="$ROOT/campuslab-infra/mq/demo/auth-local.js"       # emisor de JWT de demostración (el mismo de la demo de RabbitMQ)
mkdir -p "$LOGS"

[ -f "$SECRETS_DIR/kafka.env" ]    || { echo "Falta $SECRETS_DIR/kafka.env (lo crea kafka/aws/deploy-kafka.sh)"; exit 1; }
[ -f "$SECRETS_DIR/postgres.env" ] || { echo "Falta $SECRETS_DIR/postgres.env (lo crea db/aws/deploy-db.sh)"; exit 1; }
# shellcheck disable=SC1091
source "$SECRETS_DIR/kafka.env"
# shellcheck disable=SC1091
source "$SECRETS_DIR/postgres.env"

# Opcional: RabbitMQ en AWS (si el clúster está encendido). Los nodos no tienen IP fija: se consultan.
RABBIT_OPTS=()
if [ -f "$SECRETS_DIR/rabbitmq.env" ]; then
  # shellcheck disable=SC1091
  source "$SECRETS_DIR/rabbitmq.env"
  N1="$(aws --region "$REGION" ec2 describe-instances --filters "Name=tag:Name,Values=campuslab-rabbitmq-1" "Name=instance-state-name,Values=running" \
         --query 'Reservations[0].Instances[0].PublicIpAddress' --output text 2>/dev/null | tr -d '\r')"
  N2="$(aws --region "$REGION" ec2 describe-instances --filters "Name=tag:Name,Values=campuslab-rabbitmq-2" "Name=instance-state-name,Values=running" \
         --query 'Reservations[0].Instances[0].PublicIpAddress' --output text 2>/dev/null | tr -d '\r')"
  if [ -n "$N1" ] && [ "$N1" != "None" ]; then
    RABBIT_OPTS=("RABBITMQ_ADDRESSES=$N1:5672,$N2:5672" "RABBITMQ_USER=$RABBITMQ_USER" "RABBITMQ_PASSWORD=$RABBITMQ_PASS")
  fi
fi

# Libera un puerto local matando al proceso que lo escucha (Git Bash en Windows)
kill_port() {
  local pid
  pid="$(netstat -ano | grep ":$1 " | grep LISTEN | awk '{print $5}' | head -1 || true)"
  [ -n "$pid" ] && taskkill //PID "$pid" //F >/dev/null 2>&1 && echo "  detenido el proceso del puerto $1"
  return 0
}

# Espera a que un puerto local responda HTTP (cualquier código distinto de 000)
wait_http() {
  for _ in $(seq 1 90); do
    [ "$(curl -s -o /dev/null -m 3 -w '%{http_code}' "$1")" != "000" ] && return 0
    sleep 2
  done
  return 1
}

# node/java (Windows) no entienden rutas /c/... de Git Bash
win_path() { command -v cygpath >/dev/null 2>&1 && cygpath -m "$1" || echo "$1"; }

# Emisor de tokens de demostración (puerto 18999). En producción los servicios validan los JWT de Azure AD (TENANT_ID);
# aquí validan los de este emisor con exactamente el mismo código y el mismo control de roles (ADMIN pasa, TECNICO recibe 403).
ensure_auth() {
  if [ "$(curl -s -o /dev/null -m 2 -w '%{http_code}' http://127.0.0.1:18999/jwks)" != "200" ]; then
    kill_port 18999
    (cd "$(dirname "$AUTH_JS")" && nohup node "$(win_path "$AUTH_JS")" > "$LOGS/auth-local.log" 2>&1 &) >/dev/null 2>&1
    sleep 2
  fi
}
admin_token() { node "$(win_path "$AUTH_JS")" --print admin; }

# launch <servicio> <puerto> <ruta de readiness> [VAR=valor ...]
launch() {
  local svc="$1" port="$2" ready="$3"; shift 3
  local dir="$ROOT/ms-campuslab-$svc" jar="$ROOT/ms-campuslab-$svc/target/ms-campuslab-$svc-1.0-SNAPSHOT.jar"
  # Se recompila siempre: un jar viejo (de antes de un cambio) haría correr código distinto al del repositorio.
  # SKIP_BUILD=1 ./start-all.sh lo evita cuando ya compilaste y quieres arrancar rápido.
  if [ "${SKIP_BUILD:-0}" != "1" ] || [ ! -f "$jar" ]; then echo "Compilando $svc..."; (cd "$dir" && mvn -q -DskipTests package); fi
  ensure_auth
  kill_port "$port"
  # Cada servicio nombra distinto la variable del tenant: TENANT_ID (bookings, audit, admins), AZURE_AD_TENANT_ID (report), AZURE_TENANT_ID (catalog)
  (cd "$dir" && env SERVER_PORT="$port" TENANT_ID=demo AZURE_AD_TENANT_ID=demo AZURE_TENANT_ID=demo \
      SPRING_SECURITY_OAUTH2_RESOURCESERVER_JWT_JWK_SET_URI=http://127.0.0.1:18999/jwks \
      KAFKA_BOOTSTRAP_SERVERS="$KAFKA_BOOTSTRAP_SERVERS" KAFKA_SERVERS="$KAFKA_BOOTSTRAP_SERVERS" \
      "$@" nohup java -jar "$(win_path "$jar")" > "$LOGS/$svc.log" 2>&1 &) >/dev/null 2>&1
  echo "Esperando a $svc (puerto $port)..."
  wait_http "http://localhost:$port$ready" || { echo "$svc no arrancó; mira $LOGS/$svc.log"; tail -15 "$LOGS/$svc.log"; return 1; }
  echo "  $svc listo.   Log: tail -f \"$LOGS/$svc.log\""
}

# Variables de base de datos de un servicio, sacadas de postgres.env (sin imprimirlas)
db_env() { # servicio -> imprime VAR=valor por línea (DB_HOST DB_PORT DB_NAME DB_USER DB_PASSWORD)
  local s; s="$(echo "$1" | tr a-z A-Z)"
  local name="${s}_DB_NAME" user="${s}_DB_USER" pass="${s}_DB_PASSWORD"
  echo "DB_HOST=$PG_HOST"; echo "DB_PORT=$PG_PORT"
  echo "DB_NAME=${!name}"; echo "DB_USER=${!user}"; echo "DB_PASSWORD=${!pass}"
}

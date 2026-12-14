#!/usr/bin/env bash
# Variables y funciones comunes de los scripts de apps/aws. Se usa con `source common.sh`.
# Región us-east-2 (una SCP bloquea EC2 en us-east-1 y us-west-2). Secretos en ~/.campuslab-aws/, fuera del repositorio.

export MSYS_NO_PATHCONV=1

REGION="${REGION:-us-east-2}"
PROJECT="campuslab-apps"
INSTANCE_TYPE="${INSTANCE_TYPE:-t3.large}"   # 8 GB: los 8 Spring Boot no caben en menos
AZ="${AZ:-us-east-2a}"
SECRETS_DIR="${SECRETS_DIR:-$HOME/.campuslab-aws}"
KEY_NAME="$PROJECT"
KEY_FILE="$SECRETS_DIR/$PROJECT.pem"
ENV_FILE="$SECRETS_DIR/apps.env"             # APPS_HOST (IP elástica), API_HOST, EIP_ALLOC_ID, INSTANCE_ID
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"         # carpeta que contiene todos los repositorios
SERVICES=(catalog bookings audit report notify mq-admin kafka-admin bff)

aws_() { aws --region "$REGION" "$@" | tr -d '\r'; }
my_ip() { curl -s https://checkip.amazonaws.com | tr -d '[:space:]'; }
instance_id() {
  aws_ ec2 describe-instances --filters "Name=tag:Name,Values=$PROJECT" \
    "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query 'Reservations[].Instances[0].InstanceId' --output text
}
sg_id() {
  aws_ ec2 describe-security-groups --filters "Name=group-name,Values=$1" --query 'SecurityGroups[0].GroupId' --output text
}
load_env() {
  [ -f "$ENV_FILE" ] || { echo "Falta $ENV_FILE: primero ejecuta ./deploy-apps.sh"; exit 1; }
  # shellcheck disable=SC1090
  source "$ENV_FILE"
}
SSH_OPTS=(-i "$KEY_FILE" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=15)
ssh_() { ssh "${SSH_OPTS[@]}" "ubuntu@$APPS_HOST" "$@"; }
scp_() { scp "${SSH_OPTS[@]}" -q "$@"; }

# Valor de una variable de un archivo .env, sin ejecutarlo
val() { grep -E "^$2=" "$1" | head -1 | cut -d= -f2- | tr -d '\r' | sed -e "s/^'\(.*\)'$/\1/" -e 's/^"\(.*\)"$/\1/'; }

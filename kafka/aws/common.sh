#!/usr/bin/env bash
# Variables y funciones comunes de los scripts de kafka/aws. Se usa con `source common.sh`.
#
# Región: us-east-2 (el SCP de la organización niega EC2 en us-east-1 y us-west-2; el AWS CLI de esta máquina viene
# configurado en us-east-1, por eso TODAS las llamadas llevan --region).
# Secretos (clave SSH y datos de la instancia): ~/.campuslab-aws/, FUERA del repositorio.

export MSYS_NO_PATHCONV=1   # Git Bash en Windows no debe reescribir rutas como /aws/service/...

REGION="${REGION:-us-east-2}"
PROJECT="${PROJECT:-campuslab-kafka}"
INSTANCE_TYPE="${INSTANCE_TYPE:-t3.large}"
AZ="${AZ:-us-east-2a}"
SECRETS_DIR="${SECRETS_DIR:-$HOME/.campuslab-aws}"
KEY_NAME="$PROJECT"
KEY_FILE="$SECRETS_DIR/$PROJECT.pem"
ENV_FILE="$SECRETS_DIR/kafka.env"          # KAFKA_HOST (IP elástica) y EIP_ALLOC_ID
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KAFKA_DIR="$(cd "$HERE/.." && pwd)"        # campuslab-infra/kafka (compose.yml y scripts/)

aws_() { aws --region "$REGION" "$@" | tr -d '\r'; }

# Mi IP pública (la que el security group debe dejar entrar)
my_ip() { curl -s https://checkip.amazonaws.com | tr -d '[:space:]'; }

# IDs de las instancias del proyecto en el estado indicado
instance_ids() { # estados separados por coma
  aws_ ec2 describe-instances --filters "Name=tag:Project,Values=campuslab" "Name=tag:Name,Values=$PROJECT" \
    "Name=instance-state-name,Values=${1:-pending,running,stopping,stopped}" \
    --query 'Reservations[].Instances[].InstanceId' --output text
}

sg_id() {
  aws_ ec2 describe-security-groups --filters "Name=group-name,Values=$PROJECT" --query 'SecurityGroups[0].GroupId' --output text
}

load_env() {
  [ -f "$ENV_FILE" ] || { echo "Falta $ENV_FILE: primero ejecuta ./deploy-kafka.sh"; exit 1; }
  # shellcheck disable=SC1090
  source "$ENV_FILE"
}

# Opciones de ssh: sin confirmar huellas (la IP elástica se reutiliza entre instancias) y sin romper la sesión por lentitud
SSH_OPTS=(-i "$KEY_FILE" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=15)
ssh_()  { ssh "${SSH_OPTS[@]}" "ubuntu@$KAFKA_HOST" "$@"; }
scp_()  { scp "${SSH_OPTS[@]}" -q "$@"; }

# Puertos que se abren a las IP autorizadas (Zookeeper 2181/2888/3888 NO se expone nunca)
PUBLIC_PORTS=(22 9092 9093 9094 8090)

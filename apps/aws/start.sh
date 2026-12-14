#!/usr/bin/env bash
# Enciende la EC2 de los microservicios; los contenedores arrancan solos.
# Si Kafka o RabbitMQ cambiaron de IP al encenderse, ejecuta además: SIN_COMPILAR=1 ./publicar.sh
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_env
aws_ ec2 start-instances --instance-ids "$INSTANCE_ID" >/dev/null
aws_ ec2 wait instance-running --instance-ids "$INSTANCE_ID"
echo "Encendida: https://$API_HOST"

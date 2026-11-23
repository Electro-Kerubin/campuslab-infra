#!/usr/bin/env bash
# Borra TODO lo de Kafka en AWS: instancia (y con ella los tópicos y mensajes), IP elástica, security group y clave SSH.
# La clave privada y el .env locales quedan en ~/.campuslab-aws (bórralos tú si quieres).
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

IDS="$(instance_ids)"
if [ -n "$IDS" ]; then
  aws_ ec2 terminate-instances --instance-ids $IDS >/dev/null
  echo "Terminando: $IDS"
  aws_ ec2 wait instance-terminated --instance-ids $IDS
fi
ALLOC="$(aws_ ec2 describe-addresses --filters "Name=tag:Name,Values=$PROJECT" --query 'Addresses[0].AllocationId' --output text)"
if [ "$ALLOC" != "None" ]; then aws_ ec2 release-address --allocation-id "$ALLOC" && echo "IP elástica liberada"; fi
SG="$(sg_id)"
if [ "$SG" != "None" ]; then aws_ ec2 delete-security-group --group-id "$SG" && echo "Security group borrado"; fi
aws_ ec2 delete-key-pair --key-name "$KEY_NAME" && echo "Clave borrada en AWS (el .pem local queda en $SECRETS_DIR)"
rm -f "$ENV_FILE"

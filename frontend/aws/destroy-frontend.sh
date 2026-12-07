#!/usr/bin/env bash
# Borra TODO lo del frontend en AWS: instancia, IP elástica, security group, clave SSH y el rol SSM.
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
if aws_ iam get-instance-profile --instance-profile-name "$ROLE_NAME" >/dev/null 2>&1; then
  aws_ iam remove-role-from-instance-profile --instance-profile-name "$ROLE_NAME" --role-name "$ROLE_NAME" || true
  aws_ iam delete-instance-profile --instance-profile-name "$ROLE_NAME" || true
  aws_ iam detach-role-policy --role-name "$ROLE_NAME" --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore || true
  aws_ iam delete-role --role-name "$ROLE_NAME" && echo "Rol SSM borrado"
fi
rm -f "$ENV_FILE"

#!/usr/bin/env bash
# Crea la EC2 de los microservicios (Docker), su IP elástica y los permisos de red. Es idempotente.
# Requiere que ya existan la base de datos, Kafka y RabbitMQ. Después: ./publicar.sh
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

MY_IP="$(my_ip)"
VPC_ID="$(aws_ ec2 describe-vpcs --filters Name=isDefault,Values=true --query 'Vpcs[0].VpcId' --output text)"
SUBNET="$(aws_ ec2 describe-subnets --filters "Name=vpc-id,Values=$VPC_ID" "Name=availability-zone,Values=$AZ" \
          "Name=default-for-az,Values=true" --query 'Subnets[0].SubnetId' --output text)"
AMI="$(aws_ ssm get-parameter --name /aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id \
        --query Parameter.Value --output text)"

if ! aws_ ec2 describe-key-pairs --key-names "$KEY_NAME" >/dev/null 2>&1; then
  aws_ ec2 create-key-pair --key-name "$KEY_NAME" --key-type ed25519 --query KeyMaterial --output text > "$KEY_FILE"
  chmod 600 "$KEY_FILE" 2>/dev/null || true
  command -v icacls >/dev/null 2>&1 && icacls "$(cygpath -w "$KEY_FILE")" /inheritance:r /grant:r "${USERNAME:-$USER}:R" >/dev/null 2>&1 || true
elif [ ! -f "$KEY_FILE" ]; then
  echo "El par de claves '$KEY_NAME' existe en AWS pero falta $KEY_FILE: bórralo y vuelve a ejecutar." >&2; exit 1
fi

# 22 solo para tu IP; 80 y 443 abiertos (APIM no tiene IP fija y Let's Encrypt valida por el 80)
SG_ID="$(sg_id "$PROJECT")"
if [ "$SG_ID" = "None" ]; then
  SG_ID="$(aws_ ec2 create-security-group --group-name "$PROJECT" --vpc-id "$VPC_ID" --description "Microservicios CampusLab" \
            --query GroupId --output text)"
  aws_ ec2 create-tags --resources "$SG_ID" --tags Key=Name,Value="$PROJECT" Key=Project,Value=campuslab
fi
allow() { aws_ ec2 authorize-security-group-ingress --group-id "$1" --protocol tcp --port "$2" "${@:3}" >/dev/null 2>&1 || true; }
allow "$SG_ID" 22  --cidr "$MY_IP/32"
allow "$SG_ID" 80  --cidr 0.0.0.0/0
allow "$SG_ID" 443 --cidr 0.0.0.0/0

USER_DATA="$SECRETS_DIR/user-data-apps.sh"
cat > "$USER_DATA" <<'EOF'
#!/bin/bash
set -eux
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y docker.io docker-compose-v2
systemctl enable --now docker
usermod -aG docker ubuntu
mkdir -p /opt/apps/jars /opt/apps/env && chown -R ubuntu: /opt/apps && chmod 700 /opt/apps/env
EOF

INSTANCE_ID="$(instance_id)"
if [ -z "$INSTANCE_ID" ] || [ "$INSTANCE_ID" = "None" ]; then
  INSTANCE_ID="$(aws_ ec2 run-instances --image-id "$AMI" --instance-type "$INSTANCE_TYPE" --key-name "$KEY_NAME" \
    --subnet-id "$SUBNET" --security-group-ids "$SG_ID" --associate-public-ip-address \
    --metadata-options HttpTokens=required,HttpEndpoint=enabled \
    --block-device-mappings 'DeviceName=/dev/sda1,Ebs={VolumeSize=20,VolumeType=gp3}' \
    --user-data "file://$(cygpath -m "$USER_DATA")" \
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$PROJECT},{Key=Project,Value=campuslab}]" \
    --query 'Instances[0].InstanceId' --output text)"
  echo "Instancia lanzada: $INSTANCE_ID"
fi
rm -f "$USER_DATA"
aws_ ec2 wait instance-running --instance-ids "$INSTANCE_ID"

ALLOC_ID="$(aws_ ec2 describe-addresses --filters "Name=tag:Name,Values=$PROJECT" --query 'Addresses[0].AllocationId' --output text)"
if [ "$ALLOC_ID" = "None" ]; then
  ALLOC_ID="$(aws_ ec2 allocate-address --domain vpc --query AllocationId --output text)"
  aws_ ec2 create-tags --resources "$ALLOC_ID" --tags Key=Name,Value="$PROJECT" Key=Project,Value=campuslab
fi
aws_ ec2 associate-address --instance-id "$INSTANCE_ID" --allocation-id "$ALLOC_ID" >/dev/null
APPS_HOST="$(aws_ ec2 describe-addresses --allocation-ids "$ALLOC_ID" --query 'Addresses[0].PublicIp' --output text)"
{
  echo "APPS_HOST=$APPS_HOST"
  echo "API_HOST=$APPS_HOST.sslip.io"
  echo "EIP_ALLOC_ID=$ALLOC_ID"
  echo "INSTANCE_ID=$INSTANCE_ID"
} > "$ENV_FILE"
chmod 600 "$ENV_FILE" 2>/dev/null || true

# Dejar entrar a esta máquina a la base de datos, Kafka y RabbitMQ.
# RDS resuelve a su IP privada dentro de la VPC (regla por security group); Kafka y RabbitMQ usan IP pública (regla por IP).
DB_SG="$(sg_id campuslab-db)"; KAFKA_SG="$(sg_id campuslab-kafka)"; MQ_SG="$(sg_id campuslab-rabbitmq)"
allow "$DB_SG" 5432 --source-group "$SG_ID"
for p in 9092 9093 9094; do allow "$KAFKA_SG" "$p" --cidr "$APPS_HOST/32"; done
for p in 5672 15672; do allow "$MQ_SG" "$p" --cidr "$APPS_HOST/32"; done

echo "IP elástica: $APPS_HOST   API: https://$APPS_HOST.sslip.io"

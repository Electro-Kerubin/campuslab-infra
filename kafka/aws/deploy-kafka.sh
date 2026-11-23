#!/usr/bin/env bash
# Crea en AWS la instancia "ec2-kafka" de CampusLab: UNA EC2 con el mismo compose.yml del clúster local
# (3 Zookeeper + 3 brokers + Kafka UI + kafka-init), el security group, la IP elástica y la clave SSH.
#
#   ./deploy-kafka.sh                                  # crea todo y espera al clúster
#   SSH_PUBKEY=~/.ssh/id_ed25519.pub ./deploy-kafka.sh # además instala TU clave pública para entrar sin el .pem
#   ALLOWED_CIDRS="1.2.3.4/32,5.6.7.8/32" ./deploy-kafka.sh   # varias IP autorizadas (tú, tu pareja, el taller)
#   ./destroy-kafka.sh                                 # lo borra todo
#
# Diseño:
#   - 1 instancia t3.large (8 GB) Ubuntu 24.04, 30 GB gp3, IMDSv2 obligatorio. Los 3 brokers comparten máquina: RF 3 real,
#     pero un único punto de falla de hardware (CONTEXT.md §7: "ec2-kafka"). Para producción serían 3 instancias.
#   - IP elástica: los brokers ANUNCIAN esta dirección (KAFKA_ADVERTISED_HOST); si cambiara al reiniciar, los clientes
#     de fuera de AWS no podrían hablar con los brokers.
#   - Security group: 22 (SSH), 9092-9094 (brokers) y 8090 (Kafka UI) SOLO desde las IP autorizadas. Zookeeper no se expone.
#   - SSH: usuario ubuntu (sudo + grupo docker). Clave privada en ~/.campuslab-aws/ (fuera del repo).
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

mkdir -p "$SECRETS_DIR"; chmod 700 "$SECRETS_DIR" 2>/dev/null || true

MY_IP="$(my_ip)"
ALLOWED_CIDRS="${ALLOWED_CIDRS:-$MY_IP/32}"
VPC_ID="$(aws_ ec2 describe-vpcs --filters Name=isDefault,Values=true --query 'Vpcs[0].VpcId' --output text)"
SUBNET="$(aws_ ec2 describe-subnets --filters "Name=vpc-id,Values=$VPC_ID" "Name=availability-zone,Values=$AZ" \
          "Name=default-for-az,Values=true" --query 'Subnets[0].SubnetId' --output text)"
AMI="$(aws_ ssm get-parameter --name /aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id \
        --query Parameter.Value --output text)"
echo "Región=$REGION  VPC=$VPC_ID  subred=$SUBNET  AMI=$AMI  tu IP=$MY_IP  IP autorizadas=$ALLOWED_CIDRS"

# ---- Clave SSH ----------------------------------------------------------------------------------
if ! aws_ ec2 describe-key-pairs --key-names "$KEY_NAME" >/dev/null 2>&1; then
  aws_ ec2 create-key-pair --key-name "$KEY_NAME" --key-type ed25519 --query KeyMaterial --output text > "$KEY_FILE"
  chmod 600 "$KEY_FILE" 2>/dev/null || true
  # ssh de Windows (PowerShell) exige que solo tu usuario pueda leer la clave
  command -v icacls >/dev/null 2>&1 && icacls "$(cygpath -w "$KEY_FILE" 2>/dev/null || echo "$KEY_FILE")" /inheritance:r /grant:r "${USERNAME:-$USER}:R" >/dev/null 2>&1 || true
  echo "Clave SSH creada: $KEY_FILE"
elif [ ! -f "$KEY_FILE" ]; then
  echo "AVISO: el par de claves '$KEY_NAME' existe en AWS pero falta $KEY_FILE. Entrarás solo con SSH_PUBKEY o borra el par: aws ec2 delete-key-pair --key-name $KEY_NAME --region $REGION" >&2
fi

# ---- Security group -----------------------------------------------------------------------------
SG_ID="$(sg_id)"
if [ "$SG_ID" = "None" ]; then
  SG_ID="$(aws_ ec2 create-security-group --group-name "$PROJECT" --vpc-id "$VPC_ID" \
            --description "Kafka CampusLab (ec2-kafka)" --query GroupId --output text)"
  aws_ ec2 create-tags --resources "$SG_ID" --tags Key=Name,Value="$PROJECT" Key=Project,Value=campuslab
  echo "Security group creado: $SG_ID"
fi
IFS=',' read -r -a CIDRS <<< "$ALLOWED_CIDRS"
for cidr in "${CIDRS[@]}"; do
  for port in "${PUBLIC_PORTS[@]}"; do
    aws_ ec2 authorize-security-group-ingress --group-id "$SG_ID" --protocol tcp --port "$port" --cidr "$cidr" >/dev/null 2>&1 || true
  done
done

# ---- user-data: Docker + (opcional) tu clave pública --------------------------------------------
USER_DATA="$SECRETS_DIR/user-data-kafka.sh"
{
  echo '#!/bin/bash'
  echo 'set -eux'
  echo 'export DEBIAN_FRONTEND=noninteractive'
  echo 'apt-get update -y'
  echo 'apt-get install -y docker.io docker-compose-v2'
  echo 'systemctl enable --now docker'
  echo 'usermod -aG docker ubuntu'
  if [ -n "${SSH_PUBKEY:-}" ] && [ -f "${SSH_PUBKEY/#\~/$HOME}" ]; then
    echo "echo '$(cat "${SSH_PUBKEY/#\~/$HOME}")' >> /home/ubuntu/.ssh/authorized_keys"
    echo "Tu clave pública (${SSH_PUBKEY}) se instalará en la instancia." >&2
  fi
} > "$USER_DATA"
USER_DATA_URI="$(command -v cygpath >/dev/null 2>&1 && cygpath -m "$USER_DATA" || echo "$USER_DATA")"

# ---- Instancia ----------------------------------------------------------------------------------
EXISTING="$(instance_ids pending,running,stopping,stopped)"
if [ -n "$EXISTING" ]; then
  echo "Ya existe la instancia ($EXISTING); no se crea otra."
else
  INSTANCE_ID="$(aws_ ec2 run-instances --image-id "$AMI" --instance-type "$INSTANCE_TYPE" --key-name "$KEY_NAME" \
    --subnet-id "$SUBNET" --security-group-ids "$SG_ID" --associate-public-ip-address \
    --metadata-options HttpTokens=required,HttpEndpoint=enabled \
    --block-device-mappings 'DeviceName=/dev/sda1,Ebs={VolumeSize=30,VolumeType=gp3}' \
    --user-data "file://$USER_DATA_URI" \
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$PROJECT},{Key=Project,Value=campuslab}]" \
    --query 'Instances[0].InstanceId' --output text)"
  echo "Instancia lanzada: $INSTANCE_ID"
fi
rm -f "$USER_DATA"
INSTANCE_ID="$(instance_ids pending,running,stopping,stopped | awk '{print $1}')"
aws_ ec2 wait instance-running --instance-ids "$INSTANCE_ID"

# ---- IP elástica (estable: los brokers la anuncian) ---------------------------------------------
ALLOC_ID="$(aws_ ec2 describe-addresses --filters "Name=tag:Name,Values=$PROJECT" --query 'Addresses[0].AllocationId' --output text)"
if [ "$ALLOC_ID" = "None" ]; then
  ALLOC_ID="$(aws_ ec2 allocate-address --domain vpc --query AllocationId --output text)"
  aws_ ec2 create-tags --resources "$ALLOC_ID" --tags Key=Name,Value="$PROJECT" Key=Project,Value=campuslab
fi
aws_ ec2 associate-address --instance-id "$INSTANCE_ID" --allocation-id "$ALLOC_ID" >/dev/null
KAFKA_HOST="$(aws_ ec2 describe-addresses --allocation-ids "$ALLOC_ID" --query 'Addresses[0].PublicIp' --output text)"
{
  echo "KAFKA_HOST=$KAFKA_HOST"
  echo "EIP_ALLOC_ID=$ALLOC_ID"
  echo "INSTANCE_ID=$INSTANCE_ID"
  echo "KAFKA_BOOTSTRAP_SERVERS=$KAFKA_HOST:9092,$KAFKA_HOST:9093,$KAFKA_HOST:9094"
} > "$ENV_FILE"
chmod 600 "$ENV_FILE" 2>/dev/null || true
echo "IP elástica: $KAFKA_HOST"

# ---- Despliega el compose -----------------------------------------------------------------------
"$HERE/apply-compose.sh"

cat <<INFO

  Kafka UI        : http://$KAFKA_HOST:8090
  Brokers         : $KAFKA_HOST:9092,$KAFKA_HOST:9093,$KAFKA_HOST:9094   (KAFKA_BOOTSTRAP_SERVERS en los microservicios)
  SSH             : ssh -i "$KEY_FILE" ubuntu@$KAFKA_HOST        (o ./ssh.sh)
  IP autorizadas  : $ALLOWED_CIDRS  (si tu IP cambia: ./my-ip.sh)
  Comprobar       : ./verify.sh        Apagar (ahorra costo): ./stop.sh        Borrar todo: ./destroy-kafka.sh
INFO

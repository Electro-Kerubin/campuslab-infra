#!/usr/bin/env bash
# Crea en AWS la instancia del frontend de CampusLab: UNA EC2 con Docker y nginx (la imagen viene de Docker Hub),
# el security group, la IP elástica, la clave SSH y un certificado HTTPS autofirmado.
#
#   ./deploy-frontend.sh                                   # crea todo (solo entra TU IP)
#   FRONTEND_IMAGE=usuario/campuslab-frontend:latest ./deploy-frontend.sh   # arranca con esa imagen de Docker Hub
#   ./deploy-frontend.sh && ./cargar-imagen-local.sh       # sin imagen en Docker Hub todavía: la construye y la sube por SSH
#   ./abrir-a-internet.sh                                  # CUANDO toque que entre cualquiera (ver README)
#   ./destroy-frontend.sh                                  # lo borra todo
#
# Diseño:
#   - t3.micro Ubuntu 24.04, 20 GB gp3, IMDSv2 obligatorio.
#   - IP elástica: la URL de la aplicación (https://<IP>) y el certificado dependen de ella.
#   - Security group: 22, 80 y 443 SOLO desde las IP autorizadas (la tuya por defecto).
#   - HTTPS: el login de Microsoft (MSAL) exige un contexto seguro. El certificado es autofirmado (el navegador avisa
#     y lo aceptas una vez); para abrirlo a otras personas se reemplaza por Let's Encrypt (README).
#   - Rol con AmazonSSMManagedInstanceCore: GitHub Actions despliega con SSM Run Command, sin abrir el 22 a internet.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

mkdir -p "$SECRETS_DIR"; chmod 700 "$SECRETS_DIR" 2>/dev/null || true

MY_IP="$(my_ip)"
ALLOWED_CIDRS="${ALLOWED_CIDRS:-$MY_IP/32}"
FRONTEND_IMAGE="${FRONTEND_IMAGE:-campuslab-frontend:local}"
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
  command -v icacls >/dev/null 2>&1 && icacls "$(cygpath -w "$KEY_FILE" 2>/dev/null || echo "$KEY_FILE")" /inheritance:r /grant:r "${USERNAME:-$USER}:R" >/dev/null 2>&1 || true
  echo "Clave SSH creada: $KEY_FILE"
elif [ ! -f "$KEY_FILE" ]; then
  echo "AVISO: el par de claves '$KEY_NAME' existe en AWS pero falta $KEY_FILE. Bórralo: aws ec2 delete-key-pair --key-name $KEY_NAME --region $REGION" >&2
  exit 1
fi

# ---- Security group -----------------------------------------------------------------------------
SG_ID="$(sg_id)"
if [ "$SG_ID" = "None" ]; then
  SG_ID="$(aws_ ec2 create-security-group --group-name "$PROJECT" --vpc-id "$VPC_ID" \
            --description "Frontend CampusLab" --query GroupId --output text)"
  aws_ ec2 create-tags --resources "$SG_ID" --tags Key=Name,Value="$PROJECT" Key=Project,Value=campuslab
  echo "Security group creado: $SG_ID"
fi
IFS=',' read -r -a CIDRS <<< "$ALLOWED_CIDRS"
for cidr in "${CIDRS[@]}"; do
  for port in "${PUBLIC_PORTS[@]}"; do
    aws_ ec2 authorize-security-group-ingress --group-id "$SG_ID" --protocol tcp --port "$port" --cidr "$cidr" >/dev/null 2>&1 || true
  done
done

# ---- Rol SSM (si la cuenta lo permite; si no, solo se pierde el despliegue desde GitHub Actions) ----
PROFILE_ARG=()
if aws_ iam get-instance-profile --instance-profile-name "$ROLE_NAME" >/dev/null 2>&1; then
  PROFILE_ARG=(--iam-instance-profile "Name=$ROLE_NAME")
else
  TRUST='{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ec2.amazonaws.com"},"Action":"sts:AssumeRole"}]}'
  if aws_ iam create-role --role-name "$ROLE_NAME" --assume-role-policy-document "$TRUST" \
        --tags Key=Project,Value=campuslab >/dev/null 2>&1 \
     && aws_ iam attach-role-policy --role-name "$ROLE_NAME" --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore \
     && aws_ iam create-instance-profile --instance-profile-name "$ROLE_NAME" >/dev/null \
     && aws_ iam add-role-to-instance-profile --instance-profile-name "$ROLE_NAME" --role-name "$ROLE_NAME"; then
    echo "Rol SSM creado: $ROLE_NAME"
    sleep 10   # IAM tarda unos segundos en propagar el perfil
    PROFILE_ARG=(--iam-instance-profile "Name=$ROLE_NAME")
  else
    echo "AVISO: no se pudo crear el rol SSM (permisos IAM). La instancia se crea sin él: el despliegue desde GitHub Actions" >&2
    echo "       no funcionará hasta resolverlo; ./deploy.sh por SSH sí." >&2
  fi
fi

# ---- user-data: Docker ---------------------------------------------------------------------------
USER_DATA="$SECRETS_DIR/user-data-frontend.sh"
cat > "$USER_DATA" <<'EOF'
#!/bin/bash
set -eux
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y docker.io docker-compose-v2 openssl
systemctl enable --now docker
usermod -aG docker ubuntu
mkdir -p /opt/frontend/certs && chown -R ubuntu: /opt/frontend
EOF
USER_DATA_URI="$(command -v cygpath >/dev/null 2>&1 && cygpath -m "$USER_DATA" || echo "$USER_DATA")"

# ---- Instancia ----------------------------------------------------------------------------------
EXISTING="$(instance_ids pending,running,stopping,stopped)"
if [ -n "$EXISTING" ]; then
  echo "Ya existe la instancia ($EXISTING); no se crea otra."
else
  INSTANCE_ID="$(aws_ ec2 run-instances --image-id "$AMI" --instance-type "$INSTANCE_TYPE" --key-name "$KEY_NAME" \
    --subnet-id "$SUBNET" --security-group-ids "$SG_ID" --associate-public-ip-address "${PROFILE_ARG[@]}" \
    --metadata-options HttpTokens=required,HttpEndpoint=enabled \
    --block-device-mappings 'DeviceName=/dev/sda1,Ebs={VolumeSize=20,VolumeType=gp3}' \
    --user-data "file://$USER_DATA_URI" \
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$PROJECT},{Key=Project,Value=campuslab}]" \
    --query 'Instances[0].InstanceId' --output text)"
  echo "Instancia lanzada: $INSTANCE_ID"
fi
rm -f "$USER_DATA"
INSTANCE_ID="$(instance_ids pending,running,stopping,stopped | awk '{print $1}')"
aws_ ec2 wait instance-running --instance-ids "$INSTANCE_ID"

# ---- IP elástica ---------------------------------------------------------------------------------
ALLOC_ID="$(aws_ ec2 describe-addresses --filters "Name=tag:Name,Values=$PROJECT" --query 'Addresses[0].AllocationId' --output text)"
if [ "$ALLOC_ID" = "None" ]; then
  ALLOC_ID="$(aws_ ec2 allocate-address --domain vpc --query AllocationId --output text)"
  aws_ ec2 create-tags --resources "$ALLOC_ID" --tags Key=Name,Value="$PROJECT" Key=Project,Value=campuslab
fi
aws_ ec2 associate-address --instance-id "$INSTANCE_ID" --allocation-id "$ALLOC_ID" >/dev/null
FRONTEND_HOST="$(aws_ ec2 describe-addresses --allocation-ids "$ALLOC_ID" --query 'Addresses[0].PublicIp' --output text)"
{
  echo "FRONTEND_HOST=$FRONTEND_HOST"
  echo "EIP_ALLOC_ID=$ALLOC_ID"
  echo "INSTANCE_ID=$INSTANCE_ID"
} > "$ENV_FILE"
chmod 600 "$ENV_FILE" 2>/dev/null || true
echo "IP elástica: $FRONTEND_HOST"

# ---- Certificado, compose y primer arranque ------------------------------------------------------
echo "== Esperando a que la instancia acepte SSH y tenga Docker..."
for _ in $(seq 1 60); do
  ssh_ 'cloud-init status --wait >/dev/null 2>&1; command -v docker >/dev/null && sudo docker info >/dev/null 2>&1' 2>/dev/null && break
  sleep 5
done
ssh_ 'echo "SSH ok: $(hostname)"'

# Certificado autofirmado para la IP (SAN = IP: sin SAN los navegadores lo rechazan). Si ya existe, se conserva.
ssh_ "[ -f /opt/frontend/certs/tls.crt ] || openssl req -x509 -newkey rsa:2048 -nodes -days 365 \
  -keyout /opt/frontend/certs/tls.key -out /opt/frontend/certs/tls.crt -subj '/CN=$FRONTEND_HOST' \
  -addext 'subjectAltName=IP:$FRONTEND_HOST' 2>/dev/null && chmod 644 /opt/frontend/certs/tls.crt && sudo chmod 644 /opt/frontend/certs/tls.key"
scp_ "$HERE/compose.yml" "$HERE/deploy.sh" "ubuntu@$FRONTEND_HOST:/opt/frontend/"
ssh_ "chmod +x /opt/frontend/deploy.sh && [ -f /opt/frontend/.env ] || echo 'FRONTEND_IMAGE=$FRONTEND_IMAGE' > /opt/frontend/.env"

if [ "$FRONTEND_IMAGE" != "campuslab-frontend:local" ]; then
  echo "== Arrancando con la imagen $FRONTEND_IMAGE"
  ssh_ "sudo /opt/frontend/deploy.sh $FRONTEND_IMAGE"
else
  echo "Sin imagen de Docker Hub todavía: ejecuta ./cargar-imagen-local.sh (o deja que el pipeline publique la primera)."
fi

cat <<INFO

  Aplicación      : https://$FRONTEND_HOST   (certificado autofirmado: el navegador avisa, acéptalo una vez)
  SSH             : ./ssh.sh                (clave: $KEY_FILE)
  IP autorizadas  : $ALLOWED_CIDRS  (si tu IP cambia: ./my-ip.sh)
  ID de instancia : $INSTANCE_ID   (secret EC2_INSTANCE_ID de GitHub)
  Apagar          : ./stop.sh      Encender: ./start.sh      Borrar todo: ./destroy-frontend.sh
  Abrir a internet: ./abrir-a-internet.sh   <-- RECUERDA hacerlo cuando otras personas deban entrar (README)
INFO

#!/usr/bin/env bash
# Crea la base de datos en la nube de CampusLab: UNA instancia AWS RDS PostgreSQL 16 con las 4 bases de los microservicios
# (bookings_db, catalog, audit_db, campuslab_report_db), cada una con su propio usuario (mínimo privilegio: solo es dueño de la suya).
#
#   ./deploy-db.sh                                   # crea RDS, security group y las 4 bases (tarda ~8 minutos)
#   ALLOWED_CIDRS="1.2.3.4/32,5.6.7.8/32" ./deploy-db.sh
#   ./psql.sh [servicio]                             # abre psql (master, o como el usuario de un servicio)
#   ./stop-db.sh | ./start-db.sh | ./destroy-db.sh
#
# Diseño: db.t4g.micro, 20 GB gp3 cifrado, sin Multi-AZ, backup de 1 día, PostgreSQL 16 (el mismo mayor que el docker local).
# Accesible desde Internet SOLO para las IP autorizadas (security group, puerto 5432) y siempre con SSL.
# Los servicios crean sus tablas con Flyway al arrancar (bookings, catalog, audit y report).
# Secretos: ~/.campuslab-aws/postgres.env (host, usuario maestro y una contraseña por servicio), fuera del repositorio.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

mkdir -p "$SECRETS_DIR"; chmod 700 "$SECRETS_DIR" 2>/dev/null || true
MY_IP="$(my_ip)"
ALLOWED_CIDRS="${ALLOWED_CIDRS:-$MY_IP/32}"
VPC_ID="$(aws_ ec2 describe-vpcs --filters Name=isDefault,Values=true --query 'Vpcs[0].VpcId' --output text)"
echo "Región=$REGION  VPC=$VPC_ID  tu IP=$MY_IP  IP autorizadas=$ALLOWED_CIDRS"

# ---- Secretos: se generan una sola vez y se reutilizan --------------------------------------------
if [ ! -f "$ENV_FILE" ]; then
  {
    echo "PG_MASTER_USER=$MASTER_USER"
    echo "PG_MASTER_PASS=$(openssl rand -hex 16)"
    for s in "${SERVICES[@]}"; do echo "$(echo "$s" | tr a-z A-Z)_DB_PASSWORD=$(openssl rand -hex 16)"; done
  } > "$ENV_FILE"
  chmod 600 "$ENV_FILE" 2>/dev/null || true
  echo "Secretos generados en $ENV_FILE"
fi
# shellcheck disable=SC1090
source "$ENV_FILE"

# ---- Security group ---------------------------------------------------------------------------------
SG_ID="$(aws_ ec2 describe-security-groups --filters "Name=group-name,Values=$PROJECT" "Name=vpc-id,Values=$VPC_ID" \
          --query 'SecurityGroups[0].GroupId' --output text)"
if [ "$SG_ID" = "None" ]; then
  SG_ID="$(aws_ ec2 create-security-group --group-name "$PROJECT" --vpc-id "$VPC_ID" --description "PostgreSQL CampusLab (RDS)" \
            --query GroupId --output text)"
  aws_ ec2 create-tags --resources "$SG_ID" --tags Key=Name,Value="$PROJECT" Key=Project,Value=campuslab
  echo "Security group creado: $SG_ID"
fi
IFS=',' read -r -a CIDRS <<< "$ALLOWED_CIDRS"
for cidr in "${CIDRS[@]}"; do
  aws_ ec2 authorize-security-group-ingress --group-id "$SG_ID" --protocol tcp --port 5432 --cidr "$cidr" >/dev/null 2>&1 || true
done

# ---- Subnet group (RDS exige subredes en al menos 2 zonas de disponibilidad) -------------------------------
if ! aws_ rds describe-db-subnet-groups --db-subnet-group-name "$PROJECT" >/dev/null 2>&1; then
  SUBNETS="$(aws_ ec2 describe-subnets --filters "Name=vpc-id,Values=$VPC_ID" "Name=default-for-az,Values=true" \
              --query 'Subnets[].SubnetId' --output text)"
  # shellcheck disable=SC2086
  aws_ rds create-db-subnet-group --db-subnet-group-name "$PROJECT" --db-subnet-group-description "CampusLab" \
    --subnet-ids $SUBNETS --tags Key=Project,Value=campuslab >/dev/null
  echo "Subnet group creado: $SUBNETS"
fi

# ---- Instancia RDS ----------------------------------------------------------------------------------
if aws_ rds describe-db-instances --db-instance-identifier "$PROJECT" >/dev/null 2>&1; then
  echo "La instancia RDS '$PROJECT' ya existe; no se crea otra."
else
  VERSION="$(aws_ rds describe-db-engine-versions --engine postgres \
              --query "DBEngineVersions[?starts_with(EngineVersion,'16.')].EngineVersion | [-1]" --output text)"
  echo "Creando RDS PostgreSQL $VERSION ($DB_CLASS)..."
  aws_ rds create-db-instance --db-instance-identifier "$PROJECT" --engine postgres --engine-version "$VERSION" \
    --db-instance-class "$DB_CLASS" --allocated-storage 20 --storage-type gp3 --storage-encrypted \
    --master-username "$PG_MASTER_USER" --master-user-password "$PG_MASTER_PASS" \
    --vpc-security-group-ids "$SG_ID" --db-subnet-group-name "$PROJECT" --publicly-accessible \
    --backup-retention-period 1 --no-multi-az --no-deletion-protection --auto-minor-version-upgrade \
    --tags Key=Name,Value="$PROJECT" Key=Project,Value=campuslab >/dev/null
fi
echo "Esperando a que RDS esté disponible (5-10 minutos)..."
aws_ rds wait db-instance-available --db-instance-identifier "$PROJECT"
PG_HOST="$(aws_ rds describe-db-instances --db-instance-identifier "$PROJECT" --query 'DBInstances[0].Endpoint.Address' --output text)"
PG_PORT=5432
echo "Endpoint: $PG_HOST"

# ---- Bases y usuarios (idempotente: se puede ejecutar de nuevo) -----------------------------------------------
echo "Creando bases de datos y usuarios..."
SQL=""
for s in "${SERVICES[@]}"; do
  U="$(db_user "$s")"; D="$(db_name "$s")"; PVAR="$(echo "$s" | tr a-z A-Z)_DB_PASSWORD"; P="${!PVAR}"
  SQL+="DO \$\$ BEGIN IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname='$U') THEN CREATE ROLE $U LOGIN PASSWORD '$P'; ELSE ALTER ROLE $U PASSWORD '$P'; END IF; END \$\$;"$'\n'
  SQL+="GRANT $U TO $PG_MASTER_USER;"$'\n'                       # RDS: el maestro necesita ser miembro del rol para crear bases a su nombre
  SQL+="SELECT 'CREATE DATABASE $D OWNER $U' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname='$D')\\gexec"$'\n'
  SQL+="REVOKE ALL ON DATABASE $D FROM PUBLIC;"$'\n'
done
printf '%s' "$SQL" | psql_ "$PG_MASTER_USER" "$PG_MASTER_PASS" postgres >/dev/null
echo "Bases creadas: $(for s in "${SERVICES[@]}"; do printf '%s ' "$(db_name "$s")"; done)"

# ---- Variables de conexión por servicio (las usan los scripts de demo y tú) ------------------------------------
{
  grep -E '^(PG_MASTER_USER|PG_MASTER_PASS|[A-Z]+_DB_PASSWORD)=' "$ENV_FILE" | sort -u
  echo "PG_HOST=$PG_HOST"
  echo "PG_PORT=$PG_PORT"
  for s in "${SERVICES[@]}"; do
    S="$(echo "$s" | tr a-z A-Z)"
    echo "${S}_DB_NAME=$(db_name "$s")"
    echo "${S}_DB_USER=$(db_user "$s")"
  done
  # report usa otro juego de variables (DB_URL / DB_USER / DB_PASS)
  echo "REPORT_DB_URL=jdbc:postgresql://$PG_HOST:$PG_PORT/$(db_name report)?sslmode=require"
} > "$ENV_FILE.new"
mv "$ENV_FILE.new" "$ENV_FILE"; chmod 600 "$ENV_FILE" 2>/dev/null || true

cat <<INFO

  Endpoint RDS        : $PG_HOST:5432   (solo desde: $ALLOWED_CIDRS, con SSL)
  Bases               : $(for s in "${SERVICES[@]}"; do printf '%s ' "$(db_name "$s")"; done)
  Credenciales        : $ENV_FILE
  Entrar con psql     : ./psql.sh           (maestro)        ./psql.sh audit      (como el usuario de audit)
  Comprobar           : ./verify.sh         Apagar: ./stop-db.sh        Borrar: ./destroy-db.sh
INFO

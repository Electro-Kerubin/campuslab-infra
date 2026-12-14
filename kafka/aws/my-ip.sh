#!/usr/bin/env bash
# Tu IP pública cambió (otra red, el taller, el celular...): deja entrar a la IP actual en los security groups del
# proyecto (Kafka, base de datos y RabbitMQ) y QUITA las IP /32 anteriores. Un solo comando, sin entrar a la consola de AWS.
#
#   ./my-ip.sh                          # reemplaza las /32 por tu IP actual
#   KEEP_CIDRS="5.6.7.8/32" ./my-ip.sh  # además conserva esas (p. ej. tu pareja de trabajo)
#   EXTRA_CIDRS="5.6.7.8/32" ./my-ip.sh # además AGREGA esas (sin quitar nada que ya estuviera)
#
# Solo toca reglas de entrada con origen /32 (IP de personas). Las reglas entre instancias (origen = otro security group) no se tocan.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

ME="$(my_ip)/32"
KEEP=",${KEEP_CIDRS:-},"
# La EC2 de los microservicios (apps/aws) entra por su IP fija: no es una IP de persona y no se debe quitar
APPS_HOST="$(grep -E '^APPS_HOST=' "$SECRETS_DIR/apps.env" 2>/dev/null | cut -d= -f2 | tr -d '\r' || true)"
[ -n "$APPS_HOST" ] && KEEP="$KEEP$APPS_HOST/32,"
echo "Tu IP actual: $ME   (región $REGION)"

for NAME in campuslab-kafka campuslab-db campuslab-rabbitmq; do
  SG="$(aws_ ec2 describe-security-groups --filters "Name=group-name,Values=$NAME" --query 'SecurityGroups[0].GroupId' --output text 2>/dev/null || echo None)"
  [ "$SG" = "None" ] || [ -z "$SG" ] && { echo "- $NAME: no existe, se omite"; continue; }
  echo "== $NAME ($SG)"
  # una línea por regla: protocolo, desde, hasta, orígenes separados por coma
  RULES="$(aws_ ec2 describe-security-groups --group-ids "$SG" \
            --query 'SecurityGroups[0].IpPermissions[].[IpProtocol,FromPort,ToPort,IpRanges[].CidrIp|join(`,`,@)]' --output text)"
  while IFS=$'\t' read -r proto from to cidrs; do
    [ -z "${cidrs:-}" ] && continue                     # regla entre grupos: no se toca
    [ "$proto" = "tcp" ] || continue
    for c in ${cidrs//,/ }; do
      [[ "$c" == */32 ]] || continue
      if [ "$c" != "$ME" ] && [[ "$KEEP" != *",$c,"* ]]; then
        aws_ ec2 revoke-security-group-ingress --group-id "$SG" --protocol tcp --port "$from-$to" --cidr "$c" >/dev/null && echo "  - quitada $c en $from-$to"
      fi
    done
    for c in "$ME" ${EXTRA_CIDRS//,/ }; do
      aws_ ec2 authorize-security-group-ingress --group-id "$SG" --protocol tcp --port "$from-$to" --cidr "$c" >/dev/null 2>&1 \
        && echo "  + agregada $c en $from-$to" || true
    done
  done <<< "$RULES"
done
echo "Listo."

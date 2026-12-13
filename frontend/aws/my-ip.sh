#!/usr/bin/env bash
# Tu IP pública cambió (otra red, el taller, el celular...): deja entrar a la IP actual en el security group del frontend
# y QUITA las IP /32 anteriores.
#
#   ./my-ip.sh                          # reemplaza las /32 por tu IP actual
#   KEEP_CIDRS="5.6.7.8/32" ./my-ip.sh  # además conserva esas (p. ej. tu pareja de trabajo)
#
# Solo toca reglas con origen /32 (IP de personas). Si abriste la aplicación a internet (0.0.0.0/0) esa regla no se toca.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

ME="$(my_ip)/32"
KEEP=",${KEEP_CIDRS:-},"
SG="$(sg_id)"
[ "$SG" != "None" ] || { echo "No existe el security group $PROJECT"; exit 1; }
echo "Tu IP actual: $ME   (security group $SG)"

RULES="$(aws_ ec2 describe-security-groups --group-ids "$SG" \
          --query 'SecurityGroups[0].IpPermissions[].[IpProtocol,FromPort,ToPort,IpRanges[].CidrIp|join(`,`,@)]' --output text)"
while IFS=$'\t' read -r proto from to cidrs; do
  [ -z "${cidrs:-}" ] && continue
  [ "$proto" = "tcp" ] || continue
  for c in ${cidrs//,/ }; do
    [[ "$c" == */32 ]] || continue
    if [ "$c" != "$ME" ] && [[ "$KEEP" != *",$c,"* ]]; then
      aws_ ec2 revoke-security-group-ingress --group-id "$SG" --protocol tcp --port "$from-$to" --cidr "$c" >/dev/null && echo "  - quitada $c en $from-$to"
    fi
  done
  aws_ ec2 authorize-security-group-ingress --group-id "$SG" --protocol tcp --port "$from-$to" --cidr "$ME" >/dev/null 2>&1 \
    && echo "  + agregada $ME en $from-$to" || true
done <<< "$RULES"
echo "Listo."

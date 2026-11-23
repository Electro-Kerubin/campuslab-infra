#!/usr/bin/env bash
# Permite (o deja de permitir) el botón "Conectar -> EC2 Instance Connect" de la CONSOLA WEB de AWS.
#
# El navegador no se conecta desde tu IP sino desde un rango propio de AWS (servicio EC2_INSTANCE_CONNECT, p. ej. 3.16.146.0/29 en
# us-east-2). Si el security group solo deja entrar el puerto 22 a tu /32, el botón falla con
# "No se pudo conectar a la instancia / Error al establecer la conexión SSH". Esta regla abre el 22 SOLO a ese rango de AWS
# (no al mundo; además la consola exige tu sesión IAM y sube una clave efímera de 60 segundos).
#
#   ./console-ssh.sh on      # agrega la regla
#   ./console-ssh.sh off     # la quita
#   ./console-ssh.sh         # muestra si está activa
#
# Es opcional: el SSH desde tu terminal (./ssh.sh o `ssh -i ...pem ubuntu@IP`) funciona sin esto.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

SG="$(sg_id)"; [ "$SG" != "None" ] || { echo "No existe el security group $PROJECT"; exit 1; }
EIC="$(curl -s https://ip-ranges.amazonaws.com/ip-ranges.json \
        | python -c "import sys,json; print([p['ip_prefix'] for p in json.load(sys.stdin)['prefixes'] if p['service']=='EC2_INSTANCE_CONNECT' and p['region']=='$REGION'][0])" 2>/dev/null || true)"
EIC="${EIC:-3.16.146.0/29}"

active() { aws_ ec2 describe-security-groups --group-ids "$SG" --query "SecurityGroups[0].IpPermissions[?FromPort==\`22\`].IpRanges[].CidrIp" --output text | grep -q "$EIC"; }

case "${1:-status}" in
  on)  aws_ ec2 authorize-security-group-ingress --group-id "$SG" --protocol tcp --port 22 --cidr "$EIC" >/dev/null 2>&1 || true
       echo "Activado: puerto 22 abierto solo a $EIC (EC2 Instance Connect de la consola)." ;;
  off) aws_ ec2 revoke-security-group-ingress --group-id "$SG" --protocol tcp --port 22 --cidr "$EIC" >/dev/null 2>&1 || true
       echo "Desactivado: el puerto 22 vuelve a quedar solo para tus IP." ;;
  *)   if active; then echo "Activo ($EIC)."; else echo "Inactivo: el botón Conectar de la consola no funcionará. Actívalo con: ./console-ssh.sh on"; fi ;;
esac

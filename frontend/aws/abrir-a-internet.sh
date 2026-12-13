#!/usr/bin/env bash
# EXPONE el frontend a internet: abre 80 y 443 a todo el mundo (0.0.0.0/0). El SSH (22) sigue restringido a tu IP.
# Es lo que hay que hacer cuando otras personas (profesor, compañeros, clientes) deban entrar. Ver el checklist en README.md.
#
#   ./abrir-a-internet.sh            # pide confirmación
#   ./abrir-a-internet.sh --cerrar   # vuelve a dejar solo tu IP
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
SG="$(sg_id)"
[ "$SG" != "None" ] || { echo "No existe el security group $PROJECT"; exit 1; }

if [ "${1:-}" = "--cerrar" ]; then
  for port in 80 443; do
    aws_ ec2 revoke-security-group-ingress --group-id "$SG" --protocol tcp --port "$port" --cidr 0.0.0.0/0 >/dev/null 2>&1 || true
  done
  echo "Cerrado: 80 y 443 vuelven a admitir solo las IP autorizadas."
  exit 0
fi

cat <<'AVISO'
Vas a abrir los puertos 80 y 443 a TODO internet. Antes de hacerlo comprueba el checklist (README.md):
  1. Certificado: el autofirmado muestra una advertencia a los demás. Lo ideal es un dominio con Let's Encrypt.
  2. Entra ID: la URL pública (https://IP o dominio) debe estar como Redirect URI (SPA) en la App Registration.
  3. APIM: la URL pública debe estar en la política CORS (campuslab-infra/apim/policy-v1.xml) y aplicada.
  4. La API y el BFF: revisa los límites (rate limit del APIM) y que solo haya datos de prueba.
AVISO
read -r -p "¿Abrir a internet? (escribe SI): " ok
[ "$ok" = "SI" ] || { echo "Cancelado."; exit 1; }
for port in 80 443; do
  aws_ ec2 authorize-security-group-ingress --group-id "$SG" --protocol tcp --port "$port" --cidr 0.0.0.0/0 >/dev/null 2>&1 || true
done
echo "Abierto. Para volver atrás: ./abrir-a-internet.sh --cerrar"

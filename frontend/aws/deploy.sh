#!/usr/bin/env bash
# Se ejecuta EN la instancia (/opt/frontend/deploy.sh). Lo invoca el pipeline por SSM o tú por SSH:
#   sudo /opt/frontend/deploy.sh <imagen>      p. ej. usuario/campuslab-frontend:<sha>
# Cambia la imagen en .env, la descarga y recrea el contenedor. Si no se indica imagen, reaplica la actual.
set -euo pipefail
cd /opt/frontend
IMAGE="${1:-}"
if [ -n "$IMAGE" ]; then
  # solo se aceptan nombres de imagen válidos (el valor llega desde fuera: se evita inyectar comandos)
  [[ "$IMAGE" =~ ^[A-Za-z0-9._/:-]+$ ]] || { echo "Nombre de imagen inválido: $IMAGE" >&2; exit 1; }
  echo "FRONTEND_IMAGE=$IMAGE" > .env
fi
# la imagen cargada a mano (docker load) no está en ningún registro: si no se puede descargar, se usa la local
docker compose pull --quiet 2>/dev/null || echo "Sin registro para esta imagen: se usa la local"
docker compose up -d --remove-orphans
# comprobación: la aplicación responde por HTTPS (certificado autofirmado: -k)
for _ in $(seq 1 15); do
  curl -ksf -o /dev/null https://localhost/ && { echo "OK: $(cat .env)"; docker image prune -f >/dev/null; exit 0; }
  sleep 2
done
echo "El frontend no respondió tras el despliegue" >&2
docker compose logs --tail 30 >&2
exit 1

#!/usr/bin/env bash
# Construye la imagen del frontend en tu máquina y la sube a la instancia por SSH (sin pasar por Docker Hub).
# Sirve para el primer arranque o para probar antes de que el pipeline haya publicado algo.
#
#   ./cargar-imagen-local.sh [ruta-al-repo-del-frontend]     # por defecto: ../../../../CampusLab---Frontend
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_env
REPO="${1:-$HERE/../../../CampusLab---Frontend}"
REPO="$(cd "$REPO" && pwd)"
# docker de Windows no entiende rutas /c/...: se pasa en formato Windows si existe cygpath
REPO_DOCKER="$(command -v cygpath >/dev/null 2>&1 && cygpath -m "$REPO" || echo "$REPO")"
[ -f "$REPO/Dockerfile" ] || { echo "No encuentro el Dockerfile en $REPO"; exit 1; }
TAG="campuslab-frontend:local"

echo "== Construyendo $TAG (linux/amd64: la instancia es x86)"
docker build --platform linux/amd64 -t "$TAG" "$REPO_DOCKER"
echo "== Subiendo la imagen por SSH"
docker save "$TAG" | ssh_ 'sudo docker load'
ssh_ "sudo /opt/frontend/deploy.sh $TAG"
echo "Listo: https://$FRONTEND_HOST"

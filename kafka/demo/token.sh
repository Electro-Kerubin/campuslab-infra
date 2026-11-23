#!/usr/bin/env bash
# Imprime el token ADMIN de demostración y lo copia al portapapeles (botón "Authorize" de Swagger: http://localhost:8087/swagger-ui.html).
# ./token.sh tecnico  -> token sin permisos de administración (kafka-admin debe responder 403)
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
ensure_auth
TOKEN="$(node "$(win_path "$AUTH_JS")" --print "${1:-admin}")" || { echo "Primero ejecuta ./start-all.sh"; exit 1; }
echo "$TOKEN"
if command -v clip >/dev/null 2>&1; then printf '%s' "$TOKEN" | clip && echo "(copiado al portapapeles)" >&2; fi

#!/usr/bin/env bash
# Detiene los servicios locales de la demostración (no toca AWS).
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
for p in 8081 8082 8083 8086 8087 18999; do kill_port "$p"; done
echo "Servicios locales detenidos."

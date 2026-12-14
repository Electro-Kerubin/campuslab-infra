#!/usr/bin/env bash
# Apaga la EC2 de los microservicios (la IP elástica y el disco se siguen cobrando).
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_env
aws_ ec2 stop-instances --instance-ids "$INSTANCE_ID" >/dev/null && echo "Apagando $INSTANCE_ID"

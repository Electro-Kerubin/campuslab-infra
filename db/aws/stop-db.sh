#!/usr/bin/env bash
# Apaga la instancia RDS (no se paga cómputo; el almacenamiento sí). OJO: AWS la vuelve a encender sola a los 7 días.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
aws_ rds stop-db-instance --db-instance-identifier "$PROJECT" >/dev/null
echo "Apagando RDS (tarda unos minutos)..."
aws_ rds wait db-instance-stopped --db-instance-identifier "$PROJECT" 2>/dev/null || sleep 60
aws_ rds describe-db-instances --db-instance-identifier "$PROJECT" --query 'DBInstances[0].DBInstanceStatus' --output text
echo "Para volver a encenderla: ./start-db.sh (el endpoint no cambia)"

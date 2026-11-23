#!/usr/bin/env bash
# Enciende la instancia RDS (el endpoint no cambia). Tarda unos minutos.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
STATE="$(aws_ rds describe-db-instances --db-instance-identifier "$PROJECT" --query 'DBInstances[0].DBInstanceStatus' --output text)"
[ "$STATE" = "stopped" ] && aws_ rds start-db-instance --db-instance-identifier "$PROJECT" >/dev/null && echo "Encendiendo..."
aws_ rds wait db-instance-available --db-instance-identifier "$PROJECT"
echo "RDS disponible: $(aws_ rds describe-db-instances --db-instance-identifier "$PROJECT" --query 'DBInstances[0].Endpoint.Address' --output text)"

#!/usr/bin/env bash
# Borra la RDS de CampusLab (y con ella TODOS los datos de las 4 bases, sin snapshot final), el subnet group y el security group.
# Los secretos locales (~/.campuslab-aws/postgres.env) se conservan.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
if aws_ rds describe-db-instances --db-instance-identifier "$PROJECT" >/dev/null 2>&1; then
  aws_ rds delete-db-instance --db-instance-identifier "$PROJECT" --skip-final-snapshot --delete-automated-backups >/dev/null
  echo "Borrando la instancia RDS (tarda unos minutos)..."
  aws_ rds wait db-instance-deleted --db-instance-identifier "$PROJECT"
fi
aws_ rds delete-db-subnet-group --db-subnet-group-name "$PROJECT" 2>/dev/null && echo "Subnet group borrado"
SG="$(aws_ ec2 describe-security-groups --filters "Name=group-name,Values=$PROJECT" --query 'SecurityGroups[0].GroupId' --output text)"
[ "$SG" != "None" ] && aws_ ec2 delete-security-group --group-id "$SG" && echo "Security group borrado"
echo "Listo."

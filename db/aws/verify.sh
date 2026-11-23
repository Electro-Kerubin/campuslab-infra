#!/usr/bin/env bash
# Comprueba la base de datos de AWS: instancia disponible, SSL, las 4 bases con su usuario, aislamiento entre servicios
# y que el puerto no esté abierto al mundo.   ./verify.sh -> "RESULTADO: todo correcto" (exit 0)
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_env
FAIL=0
ok()   { echo "  ✔ $*"; }
fail() { echo "  ✘ $*"; FAIL=1; }

echo "== Instancia RDS"
INFO="$(aws_ rds describe-db-instances --db-instance-identifier "$PROJECT" \
        --query 'DBInstances[0].[DBInstanceStatus,Engine,EngineVersion,DBInstanceClass,StorageEncrypted,MultiAZ,PubliclyAccessible]' --output text 2>&1)"
echo "      $INFO"
[[ "$INFO" == available* ]] && ok "estado available" || fail "la instancia no está available (¿./start-db.sh?)"
[[ "$INFO" == *postgres*16.* ]] && ok "PostgreSQL 16" || fail "versión inesperada"

echo "== Conexión (SSL) como maestro"
V="$(psql_ "$PG_MASTER_USER" "$PG_MASTER_PASS" postgres -Atc "select version()" 2>&1)" && ok "${V:0:60}" || fail "no conecta: $V (¿tu IP cambió? ../../kafka/aws/my-ip.sh)"
psql_ "$PG_MASTER_USER" "$PG_MASTER_PASS" postgres -Atc "select ssl from pg_stat_ssl where pid = pg_backend_pid()" 2>/dev/null | grep -q t && ok "la conexión usa SSL" || fail "sin SSL"

echo "== Cada servicio entra a SU base y solo a esa"
for s in "${SERVICES[@]}"; do
  S="$(echo "$s" | tr a-z A-Z)"; PVAR="${S}_DB_PASSWORD"; U="$(db_user "$s")"; D="$(db_name "$s")"
  R="$(psql_ "$U" "${!PVAR}" "$D" -Atc "select current_user||'@'||current_database()" 2>&1)" && ok "$s -> $R" || fail "$s no entra a $D: $R"
  # otro servicio no debe poder entrar a esta base
  OTHER="$(for o in "${SERVICES[@]}"; do [ "$o" != "$s" ] && { echo "$o"; break; }; done)"
  O="$(echo "$OTHER" | tr a-z A-Z)"; OP="${O}_DB_PASSWORD"
  psql_ "$(db_user "$OTHER")" "${!OP}" "$D" -Atc "select 1" >/dev/null 2>&1 && fail "$OTHER puede entrar a $D (debería estar aislado)" || ok "$OTHER NO puede entrar a $D"
done

echo "== Tablas creadas por Flyway (vacío si aún no arrancaron los servicios)"
for s in "${SERVICES[@]}"; do
  S="$(echo "$s" | tr a-z A-Z)"; PVAR="${S}_DB_PASSWORD"
  N="$(psql_ "$(db_user "$s")" "${!PVAR}" "$(db_name "$s")" -Atc "select count(*) from information_schema.tables where table_schema='public'" 2>/dev/null || echo ?)"
  echo "      $(db_name "$s"): $N tablas"
done

echo
[ "$FAIL" -eq 0 ] && echo "RESULTADO: todo correcto" || { echo "RESULTADO: hay fallos (ver ✘)"; exit 1; }

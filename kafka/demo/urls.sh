#!/usr/bin/env bash
# Direcciones de la demostración en la nube (las contraseñas no se imprimen).
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
echo "Kafka UI           : http://$KAFKA_HOST:8090"
echo "Brokers            : $KAFKA_BOOTSTRAP_SERVERS"
echo "SSH a la EC2       : ssh -i ~/.campuslab-aws/campuslab-kafka.pem ubuntu@$KAFKA_HOST    (o ../aws/ssh.sh)"
echo "RDS PostgreSQL     : $PG_HOST:$PG_PORT   (entrar: ../../db/aws/psql.sh [bookings|catalog|audit|report])"
echo "kafka-admin        : http://localhost:8087/swagger-ui.html   (token: ./token.sh)"
echo "audit              : http://localhost:8086/api/audit/events"
echo "report             : http://localhost:8083/api/report/cycle-time"
echo "bookings / catalog : http://localhost:8081/api/bookings  ·  http://localhost:8082/api/catalog/resources"
echo "Logs               : $LOGS"

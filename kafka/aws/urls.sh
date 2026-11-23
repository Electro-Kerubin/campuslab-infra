#!/usr/bin/env bash
# Direcciones de Kafka en AWS y cómo entrar por SSH.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_env
echo "Kafka UI           : http://$KAFKA_HOST:8090"
echo "Brokers            : $KAFKA_BOOTSTRAP_SERVERS      (KAFKA_BOOTSTRAP_SERVERS en los microservicios)"
echo "SSH (Git Bash)     : ssh -i ~/.campuslab-aws/$PROJECT.pem ubuntu@$KAFKA_HOST        o ./ssh.sh"
echo "SSH (PowerShell)   : ssh -i \$env:USERPROFILE\\.campuslab-aws\\$PROJECT.pem ubuntu@$KAFKA_HOST"
echo "Estado             : $(aws_ ec2 describe-instances --instance-ids "$INSTANCE_ID" --query 'Reservations[0].Instances[0].[State.Name,InstanceType]' --output text 2>/dev/null)"

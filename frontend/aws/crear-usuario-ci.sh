#!/usr/bin/env bash
# Crea el usuario IAM que usa GitHub Actions para desplegar (solo puede ejecutar comandos SSM en ESTA instancia) y guarda
# sus claves en ~/.campuslab-aws/frontend-ci-keys.txt (no se imprimen). Cópialas como secrets del repositorio del frontend
# (AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY) y bórralas del archivo.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_env
USER_NAME="$PROJECT-ci"
ACCOUNT="$(aws_ sts get-caller-identity --query Account --output text)"
POLICY=$(cat <<JSON
{"Version":"2012-10-17","Statement":[
 {"Effect":"Allow","Action":"ssm:SendCommand","Resource":["arn:aws:ec2:$REGION:$ACCOUNT:instance/$INSTANCE_ID","arn:aws:ssm:$REGION::document/AWS-RunShellScript"]},
 {"Effect":"Allow","Action":["ssm:GetCommandInvocation","ssm:ListCommandInvocations"],"Resource":"*"}]}
JSON
)
aws_ iam get-user --user-name "$USER_NAME" >/dev/null 2>&1 || aws_ iam create-user --user-name "$USER_NAME" --tags Key=Project,Value=campuslab >/dev/null
aws_ iam put-user-policy --user-name "$USER_NAME" --policy-name deploy-frontend --policy-document "$POLICY"
OUT="$SECRETS_DIR/frontend-ci-keys.txt"
aws_ iam create-access-key --user-name "$USER_NAME" --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text > "$OUT"
chmod 600 "$OUT" 2>/dev/null || true
echo "Usuario $USER_NAME creado. Claves en $OUT (ID y secreto separados por tabulador)."
echo "Secrets de GitHub a crear: AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY, EC2_INSTANCE_ID=$INSTANCE_ID, DOCKERHUB_USERNAME, DOCKERHUB_TOKEN"

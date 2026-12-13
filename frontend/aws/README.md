# Frontend de CampusLab en AWS

Una EC2 (`t3.micro`, us-east-2) con Docker y nginx sirve el frontend Angular por HTTPS. La imagen se construye y publica en Docker Hub desde el repositorio del frontend (`.github/workflows/frontend-ci.yml`) y el pipeline la despliega en la instancia con SSM.

```
git push (main/dev) ─► GitHub Actions: lint + pruebas + build ─► imagen a Docker Hub ─► SSM Run Command ─► EC2
                                                                                                      │
                                      tu IP ─── 443 (HTTPS, certificado autofirmado) ────────────────┘
                                                      │
                                                      └─► Azure APIM ─► BFF ─► microservicios
```

## Estado actual: solo entra tu IP

El security group `campuslab-frontend` admite 22, 80 y 443 **únicamente desde la IP del dueño** (`/32`). Nadie más puede abrir la aplicación todavía.

| Comando | Qué hace |
|---|---|
| `./deploy-frontend.sh` | Crea instancia, IP elástica, security group, clave SSH, rol SSM y certificado |
| `./cargar-imagen-local.sh` | Construye la imagen en tu PC y la sube por SSH (primer arranque, o sin Docker Hub) |
| `./my-ip.sh` | Tu IP cambió: autoriza la actual y quita las anteriores |
| `./stop.sh` / `./start.sh` | Apaga / enciende (apagada solo cuesta el disco y la IP elástica) |
| `./ssh.sh` | Entra a la instancia (`/opt/frontend`) |
| `./crear-usuario-ci.sh` | Crea el usuario IAM mínimo para GitHub Actions |
| `./abrir-a-internet.sh` | **Expone la aplicación a todo internet** (ver abajo) |
| `./destroy-frontend.sh` | Borra todo |

## Secrets del repositorio del frontend (GitHub → Settings → Secrets → Actions)

| Secret | Valor |
|---|---|
| `DOCKERHUB_USERNAME` | Tu usuario de Docker Hub |
| `DOCKERHUB_TOKEN` | Un access token de Docker Hub (Account settings → Personal access tokens), con permiso de lectura y escritura |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | Salen de `./crear-usuario-ci.sh` (archivo `~/.campuslab-aws/frontend-ci-keys.txt`; bórralo después) |
| `EC2_INSTANCE_ID` | `INSTANCE_ID` en `~/.campuslab-aws/frontend.env` |

El repositorio de Docker Hub `<usuario>/campuslab-frontend` debe ser **público**: la instancia lo descarga sin iniciar sesión.

## Pendiente manual: Redirect URI en Entra ID

Hoy hay que registrar `https://<IP elástica>` como Redirect URI (tipo **Single-page application**) en la App Registration `34af23ca-2be7-4f00-93bb-a6e711c38dba` del tenant `7da49cdc-96c1-4342-bf8b-54142c0c27d8` (Azure Portal → Entra ID → App registrations → Authentication). Sin eso el login falla con `AADSB50011`. La IP está en `~/.campuslab-aws/frontend.env`.

## CHECKLIST: cuando haya que abrirlo a otras personas

Hazlo en este orden cuando alguien más (profesor, compañeros, clientes) deba entrar:

1. **Dominio y certificado.** El certificado autofirmado hace que el navegador de los demás muestre una advertencia. Consigue un dominio o subdominio (por ejemplo DuckDNS, gratis) apuntando a la IP elástica y reemplaza el certificado por uno de Let's Encrypt (`certbot certonly --standalone` en la instancia; deja `tls.crt` y `tls.key` en `/opt/frontend/certs` y reinicia el contenedor).
2. **Entra ID.** Agrega la URL pública (`https://<dominio>`) como Redirect URI SPA.
3. **APIM.** Agrega la URL pública como otro `<origin>` en `campuslab-infra/apim/policy-v1.xml` y aplica: `cd ../../apim && ./aplicar-politica.sh policy-v1.xml`.
4. **Abre los puertos:** `./abrir-a-internet.sh` (80 y 443 a `0.0.0.0/0`; el SSH sigue solo para tu IP). Para volver atrás: `./abrir-a-internet.sh --cerrar`.
5. **Revisa** los límites del APIM y del BFF, y que solo haya datos de prueba.

## Costos

Encendida: unos US$0,01 por hora (t3.micro) más la IP elástica (~US$3,6 al mes). Apagada con `./stop.sh`: solo disco (~US$1,6 al mes) e IP elástica. Con `./destroy-frontend.sh` queda en cero.

# Kafka en AWS (`ec2-kafka`)

El mismo clúster del [`compose.yml`](../compose.yml) local (3 Zookeeper + 3 brokers + Kafka UI + `kafka-init`) desplegado en **una instancia EC2**, como define
CONTEXT.md §7. Los microservicios (en tu PC o en otra EC2) se conectan a los brokers por la **IP elástica** de la instancia.

```
  tu PC ── SSH 22 · brokers 9092-9094 · Kafka UI 8090 (solo tus IP) ──┐
                                                                      ▼
  ┌─ EC2 t3.large · Ubuntu 24.04 · us-east-2a · IP elástica ──────────────────────────────────────┐
  │  docker compose (/opt/kafka)                                                                   │
  │    zookeeper1-3 ── quórum (2181/2888/3888, solo dentro de la instancia)                        │
  │    kafka1:9092  kafka2:9093  kafka3:9094   (anuncian  <IP elástica>:909x  a los clientes)      │
  │    kafka-ui:8090      kafka-init (crea los 4 tópicos y termina)                                │
  └────────────────────────────────────────────────────────────────────────────────────────────────┘
```

## Archivos

| Script | Para qué sirve |
|---|---|
| `deploy-kafka.sh` | Crea la clave SSH, el security group, la instancia, la IP elástica y despliega el compose (idempotente) |
| `apply-compose.sh` | Copia `compose.yml` + `scripts/` a la instancia y hace `docker compose up -d` (para actualizar sin recrear) |
| `verify.sh` | SSH, contenedores, puertos, Kafka UI, tópicos con RF 3 e ida y vuelta de un mensaje **desde tu PC** |
| `ssh.sh` | Entra por SSH (`./ssh.sh` interactivo, o `./ssh.sh 'docker ps'`) |
| `my-ip.sh` | Tu IP cambió: autoriza la actual y quita las anteriores (también en los SG de la BD y RabbitMQ) |
| `console-ssh.sh` | Opcional: habilita (`on`) o cierra (`off`) el botón *Conectar* de la consola web de AWS |
| `add-key.sh` | Autoriza otra clave pública SSH (la tuya de siempre, tu pareja de trabajo) |
| `stop.sh` / `start.sh` | Apagar / encender sin perder datos (apagada solo se paga el disco y la IP) |
| `urls.sh` | Direcciones y comandos de acceso |
| `destroy-kafka.sh` | Borra todo (instancia, IP elástica, security group, clave) |

## Acceso SSH

Usuario **`ubuntu`** (con `sudo` y grupo `docker`), clave privada en `~/.campuslab-aws/campuslab-kafka.pem` (`C:\Users\<tú>\.campuslab-aws\`).

```bash
./ssh.sh                                                     # sesión interactiva
ssh -i ~/.campuslab-aws/campuslab-kafka.pem ubuntu@<IP elástica>                   # Git Bash
ssh -i $env:USERPROFILE\.campuslab-aws\campuslab-kafka.pem ubuntu@<IP elástica>    # PowerShell
```

Dentro: `cd /opt/kafka`, `sudo docker ps`, `sudo docker logs -f campuslab-kafka-1`, `sudo docker exec campuslab-kafka-1 bash /scripts/inspect.sh`,
`sudo docker compose ps`. Para usar **tu propia clave** (sin el `.pem`): `./add-key.sh ~/.ssh/id_ed25519.pub`, o al desplegar `SSH_PUBKEY=~/.ssh/id_ed25519.pub ./deploy-kafka.sh`.

| Si... | Haz |
|---|---|
| `Connection timed out` | Tu IP pública cambió (otra red/celular): `./my-ip.sh` |
| Varias personas o lugares | `ALLOWED_CIDRS="ip1/32,ip2/32" ./deploy-kafka.sh` al crear, o `EXTRA_CIDRS="ip2/32" ./my-ip.sh` después |
| `UNPROTECTED PRIVATE KEY FILE` (PowerShell) | `icacls $env:USERPROFILE\.campuslab-aws\campuslab-kafka.pem /inheritance:r /grant:r "$env:USERNAME:R"` |
| Botón **Conectar** de la consola de AWS falla ("Error al establecer la conexión SSH") | El navegador se conecta desde un rango de AWS (`EC2_INSTANCE_CONNECT`), no desde tu IP, y el security group solo deja entrar a tus IP. Es opcional: `./console-ssh.sh on` abre el 22 **solo** a ese rango de AWS (y `off` lo cierra). El SSH desde tu terminal no lo necesita |
| Perdiste el `.pem` | Con `./console-ssh.sh on` activo: consola de AWS → EC2 → la instancia → *Conectar* → **EC2 Instance Connect** (navegador), o `aws ec2-instance-connect send-ssh-public-key` |

## Qué crea y por qué

| Recurso | Detalle |
|---|---|
| Región | `us-east-2` (el SCP de la organización niega EC2 en us-east-1 y us-west-2) |
| Instancia | `t3.large` (8 GB), Ubuntu 24.04, 30 GB gp3, IMDSv2 obligatorio. 3 brokers + 3 Zookeeper + UI necesitan ~3,5 GB: una `t3.small`/`medium` no alcanza |
| IP elástica | Los brokers **anuncian** `KAFKA_ADVERTISED_HOST=<IP elástica>`; si la IP cambiara al reiniciar, los clientes de fuera de AWS no podrían hablar con los brokers (se conectarían al bootstrap y luego fallarían) |
| Security group | 22, 9092-9094 y 8090 **solo desde tus IP /32**. Zookeeper (2181/2888/3888) no se expone |
| Secretos | `~/.campuslab-aws/` (`campuslab-kafka.pem`, `kafka.env`), **fuera del repositorio** |

## Alcance de la alta disponibilidad (honesto)

Con una sola instancia el clúster **tolera la caída de uno o más brokers (contenedores)**, probado con `docker stop` por SSH (RF 3, `min.insync=2`, `acks=all`),
pero **no** la caída de la propia EC2 ni de su zona de disponibilidad: son 3 brokers en una máquina. Para producción irían en 3 instancias en 3 zonas
(mismo compose repartido, `KAFKA_BROKER_ID` y `KAFKA_ADVERTISED_HOST` por instancia, Zookeeper en las mismas). El tráfico es `PLAINTEXT` y la protección es el
security group; para exponerlo más allá de IP conocidas habría que activar TLS + SASL (`kafka-admin` ya acepta `campuslab.kafka.properties`).

## Costo (us-east-2, orientativo)

| Recurso | Encendido | Apagado |
|---|---|---|
| EC2 `t3.large` | ≈ US$0,083/h (~US$2/día) | solo el disco: ≈ US$2,4/mes |
| IP elástica | ≈ US$0,005/h | ≈ US$0,005/h (no se libera al apagar) |

`./stop.sh` al terminar de trabajar. `./destroy-kafka.sh` si ya no se necesita.

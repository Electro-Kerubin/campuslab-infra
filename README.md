# 🏗️ CampusLab - Infra

Repositorio de infraestructura compartida del proyecto **CampusLab**. Aquí vive todo lo necesario para levantar el entorno donde corren los microservicios, no el código de los microservicios en sí.

## 📋 ¿Para qué sirve este repo?

- Centraliza la configuración de **infraestructura compartida** (base de datos, mensajería, streaming) que usan varios microservicios a la vez.
- Permite levantar el **ecosistema completo** del proyecto clonando un solo repo, sin tener que pasar por cada `ms-campuslab-*` por separado.
- Separa lo que **cambia poco** (RabbitMQ, Kafka) de lo que **cambia seguido** (el código de las apps), evitando que un deploy de una app reinicie la infraestructura de mensajería.
- Refleja la separación real de instancias EC2 que propone el caso: `ec2-apps`, `ec2-mq`, `ec2-kafka` — cada una con su propio Security Group y ciclo de vida.

## 📦 Estructura

```
infra/
├── apim/
│   └── ...              # Azure API Management del BFF: scripts, políticas (CORS + JWT) y README
├── apps/
│   └── compose.yml      # orquesta los microservicios (bookings-svc, catalog-svc, notify-svc, report-svc, audit-svc)
├── db/
│   ├── aws/             # PostgreSQL en la nube: RDS con las 4 bases de los servicios (scripts + README)
│   └── datos-demo/      # carga datos de demostración en las bases locales (labs, recursos, reservas, reportes)
├── mq/
│   ├── compose.yml      # RabbitMQ (clúster de 2 nodos) + Management UI
│   ├── rabbitmq.conf    # formación automática del clúster (peer discovery)
│   ├── .env.example     # usuario, clave y cookie de Erlang (copiar a .env)
│   └── aws/             # el mismo clúster de 2 nodos en la nube (2 EC2): compose.yml + scripts + README
└── kafka/
    ├── compose.yml      # Zookeeper (3 nodos) + Kafka (3 brokers) + Kafka UI + kafka-init (crea los tópicos)
    ├── compose.dev.yml  # Kafka de desarrollo: 1 broker KRaft, sin Zookeeper (para bookings/audit/report en local)
    ├── scripts/         # create-topics · topics · groups · inspect · load-test (administración replicable)
    ├── aws/             # el mismo clúster en una EC2 (ec2-kafka): deploy, verify, ssh, my-ip, stop/start, destroy
    ├── demo/            # kit para correr los microservicios en tu PC contra Kafka y RDS de AWS + run-demo-flow.sh
    └── README.md        # topología, tuning, tolerancia a fallos y cómo probarlo
```

## 🚦 Cuándo usar cada compose

| Archivo | Se levanta cuando... | Frecuencia de cambio |
|---|---|---|
| `mq/compose.yml` | Se necesita RabbitMQ para notificaciones (colas `cmd.*`) | Baja — infraestructura estable |
| `kafka/compose.yml` | Se necesita Kafka para eventos/streaming (`bookings.events`, `audit.timeline`) | Baja — infraestructura estable |
| `kafka/compose.dev.yml` | Desarrollo local con un solo broker | Baja |
| `apps/compose.yml` | Se despliega o actualiza alguno de los microservicios | Alta — cambia con cada release |

## 🚀 Uso

```bash
# Levantar mensajería
cd mq && docker compose up -d
docker exec campuslab-rabbitmq-1 rabbitmqctl cluster_status   # deben verse rabbit@rabbitmq-1 y rabbit@rabbitmq-2
# UI: nodo 1 http://localhost:15672 · nodo 2 http://localhost:15673 (usuario/clave por defecto: campuslab/campuslab)
# Los microservicios se conectan al nodo 1. Con RABBITMQ_ADDRESSES=localhost:5672,localhost:5673 el cliente se reconecta
# al otro nodo, pero las colas clásicas viven en UN nodo: si cae ese, quedan sin servicio (ver mq/aws/README.md).
# ms-campuslab-notify/compose.yml también publica el 5672: no levantar ambos a la vez.

# RabbitMQ en la nube (AWS): 2 instancias EC2 con el compose de mq/aws/compose.yml
cd mq/aws && ./deploy-cluster.sh && ./verify.sh     # detalle y direcciones en mq/aws/README.md

# Levantar streaming
cd kafka && docker compose up -d                  # clúster del proyecto: 3 Zookeeper + 3 brokers + Kafka UI (http://localhost:8090)
# Para desarrollo local con poca memoria: un solo broker KRaft (y KAFKA_TOPIC_REPLICAS=1 en las apps)
cd kafka && docker compose -f compose.dev.yml up -d
# Detalle, scripts de administración y pruebas de tolerancia a fallos: kafka/README.md

# Levantar las apps (requiere que mq/kafka ya estén arriba si las apps dependen de ellos)
cd apps && docker compose up -d
```

## ☁️ Nube (AWS us-east-2)

| Qué | Dónde | Cómo |
|---|---|---|
| Kafka (3 Zookeeper + 3 brokers + Kafka UI) | 1 EC2 `t3.large` con IP elástica | `cd kafka/aws && ./deploy-kafka.sh` · SSH: `./ssh.sh` · [README](kafka/aws/README.md) |
| PostgreSQL (4 bases, un usuario por servicio) | AWS RDS `db.t4g.micro` | `cd db/aws && ./deploy-db.sh` · [README](db/aws/README.md) |
| RabbitMQ (clúster de 2 nodos) | 2 EC2 `t3.small` | `cd mq/aws && ./deploy-cluster.sh` · [README](mq/aws/README.md) |
| Microservicios | tu PC (o una EC2) apuntando a lo anterior | `cd kafka/demo && ./start-all.sh && ./run-demo-flow.sh` |

Secretos y claves SSH en `~/.campuslab-aws/` (fuera del repositorio). Si tu IP pública cambia: `kafka/aws/my-ip.sh` actualiza los tres security groups.
**Apaga lo que no uses** (`kafka/aws/stop.sh`, `db/aws/stop-db.sh`): son recursos con costo.

## 🔒 Security Groups (AWS EC2)

Al desplegar en EC2, abrir solo los puertos estrictamente necesarios:

| Instancia | Puertos a exponer |
|---|---|
| `ec2-mq` | AMQP `5672`, Management UI (según config) |
| `ec2-kafka` | Kafka `9092`-`9094` (brokers), Kafka UI `8090`; Zookeeper `2181` solo entre brokers, nunca público |
| `ec2-apps` | Puertos HTTP internos de cada microservicio (no exponer públicamente salvo lo que pase por API Gateway) |

## ⚠️ Qué NO va en este repo

- El `Dockerfile` de cada microservicio (vive en el propio repo del microservicio).
- Código de aplicación de cualquier tipo.
- Credenciales o secretos en texto plano — usar variables de entorno o un gestor de secretos.

## 🕓 Cuándo se creó / por qué

Este repo se incorpora al proyecto cuando una evaluación exige explícitamente RabbitMQ, Kafka o despliegue en EC2 — no es necesario mantenerlo desde el primer EP si esa evaluación aún no lo pide.

## 👥 Equipo

- *(completar con integrantes del equipo)*
# campuslab-infra

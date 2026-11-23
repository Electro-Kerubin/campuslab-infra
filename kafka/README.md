# Kafka en CampusLab

Streaming de eventos del proyecto: **Zookeeper (3 nodos) + Kafka (3 brokers) + Kafka UI**, los tópicos con su retención y
las herramientas para administrarlos. Convive con RabbitMQ (`../mq`) sin tocarlo: son dos plataformas con trabajos distintos.

| | RabbitMQ (`../mq`) | Kafka (este directorio) |
|---|---|---|
| Qué transporta | **Comandos**: "envía este correo", "genera este PDF" | **Eventos**: "la reserva 7 pasó a APROBADA" |
| Quién lo recibe | Un solo consumidor; el mensaje se borra al procesarse | Todos los que se suscriban; el evento se conserva (7–30 días) |
| Para qué | Tareas asíncronas con reintento y DLQ | Reportería, auditoría, reproceso (replay) |
| Servicios | bookings → **notify** | bookings → **audit**, **report** |

Un cambio de estado de una reserva dispara las dos cosas desde `ms-campuslab-bookings`: el comando por RabbitMQ y el evento por
Kafka. Cada una falla por separado: si Kafka está caído, el correo sale igual (y al revés).

## Levantar

```bash
docker compose up -d          # 3 Zookeeper + 3 brokers + Kafka UI + kafka-init (crea los tópicos y termina)
docker compose ps             # los 3 brokers en "healthy"
docker compose logs kafka-init
```

| Qué | Dónde |
|---|---|
| Kafka UI (tópicos, mensajes, consumer groups, lag) | http://localhost:8090 |
| Brokers desde el computador | `localhost:9092`, `localhost:9093`, `localhost:9094` |
| Brokers entre contenedores | `kafka1:29092`, `kafka2:29092`, `kafka3:29092` |

Los microservicios usan `KAFKA_BOOTSTRAP_SERVERS=localhost:9092,localhost:9093,localhost:9094`. Con **varios** brokers en la lista,
si uno cae el cliente descubre el clúster por los otros.

> Con poca memoria: `docker compose -f compose.dev.yml up -d` levanta un único broker (KRaft, sin Zookeeper). Con un solo broker
> no caben 3 réplicas: definir `KAFKA_TOPIC_REPLICAS=1` antes de arrancar los microservicios.

## Tópicos

La topología (CONTEXT.md §9). La crea `kafka-init` con `scripts/create-topics.sh`; también la declaran las aplicaciones
(`KafkaTopicConfig`) y la aprovisiona `ms-campuslab-kafka-admin` (`POST /api/kafka/topics/provision`).

| Tópico | Particiones | Réplicas | `min.insync` | `cleanup.policy` | Retención | Productor → Consumidores |
|---|---|---|---|---|---|---|
| `bookings.events` | 3 | 3 | 2 | `delete` | 7 días | bookings → **audit-group**, **report-group** |
| `audit.timeline` | 3 | 3 | 2 | `compact,delete` | 30 días | audit → **report-timeline-group** |
| `bookings.events.DLT` | 3 | 3 | 2 | `delete` | 14 días | audit y report (los fallidos) |
| `audit.timeline.DLT` | 3 | 3 | 2 | `delete` | 14 días | report (los fallidos) |

**Por qué cada parámetro**

- **3 particiones** = paralelismo máximo de un consumer group: hasta 3 instancias de `audit` (o de `report`) trabajan a la vez. Más
  consumidores que particiones quedarían ociosos.
- **Clave = `bookingId`**: todos los eventos de una reserva caen en la misma partición, así se procesan **en orden**
  (SOLICITADA → APROBADA → … → DEVUELTA). Sin clave, dos instancias podrían procesar APROBADA antes que SOLICITADA.
- **3 réplicas + `min.insync.replicas=2` + productor con `acks=all`**: una escritura confirmada la tienen al menos 2 brokers. Si cae
  un broker no se pierde nada ni se detiene el servicio; si caen dos, las escrituras se rechazan (preferimos fallar a perder datos).
  `unclean.leader.election=false` impide que una réplica atrasada se convierta en líder.
- **`bookings.events` con `delete` y 7 días**: es el registro de lo que pasó; una semana alcanza para sumar un consumidor nuevo o
  reprocesar tras un error, sin crecer indefinidamente.
- **`audit.timeline` con `compact,delete`**: es un tópico de **estado**, no de eventos. `compact` conserva solo el **último** mensaje
  de cada reserva (su resumen más reciente: estado, primer y último hecho, cantidad de hechos); `delete` además descarta lo que pase de
  30 días. Un consumidor nuevo recibe el estado actual de cada reserva sin repasar todo el historial. La compactación solo actúa sobre
  segmentos **cerrados**: por eso `segment.ms=1 día` y `min.cleanable.dirty.ratio=0.1`.
- **DLT 14 días**: tiempo para entender por qué falló (headers `kafka_dlt-exception-message`, `kafka_dlt-original-topic`) y reprocesar.

## Consumer groups

| Grupo | Servicio | Lee | Por qué es un grupo aparte |
|---|---|---|---|
| `audit-group` | ms-campuslab-audit | `bookings.events` | Guarda cada hecho en su base. Avanza a su ritmo |
| `report-group` | ms-campuslab-report | `bookings.events` | Calcula KPIs (reservas por hora, uso de recursos). Lee **el mismo** tópico que audit, independiente: si uno se atrasa o cae, el otro sigue |
| `report-timeline-group` | ms-campuslab-report | `audit.timeline` | KPI de tiempo de ciclo. Otro tópico, otro progreso; su falla no frena a `report-group` |

- **Distintos grupos sobre un mismo tópico** → cada uno recibe **todos** los eventos (patrón "publicar/suscribir").
- **Varias instancias del mismo grupo** → se **reparten** las particiones (balanceo de carga y resiliencia): basta arrancar otra
  instancia del servicio con otro `SERVER_PORT` y Kafka reasigna particiones solo (`CooperativeStickyAssignor`: solo se mueven las
  necesarias, el resto sigue consumiendo). Si una cae, sus particiones pasan a las demás.
- Cada servicio corre con `concurrency: 3` (un hilo por partición).

Ver el estado: `scripts/groups.sh list | describe <grupo> | lag`, o Kafka UI → *Consumers*, o `GET /api/kafka/consumer-groups`.

## Cómo se maneja un mensaje que falla

```
bookings.events ──► audit / report ──► ok ───────────────────────────────► offset confirmado
                         │
                         ├─ mensaje inválido (JSON ilegible, sin bookingId...) ─► DLT, sin reintentos
                         └─ falla transitoria (BD caída...) ─► reintento 1s ─► 2s ─► (3 intentos) ─► DLT
```

- **Validación del payload** (Bean Validation) antes de ejecutar lógica: un mensaje basura no llega al negocio.
- **Reintentos con backoff exponencial** (1 s, 2 s): un error transitorio se supera solo, sin "tormenta" de reintentos.
- **DLT** (`<tópico>.DLT`): el mensaje original, intacto, con headers que explican la causa. El consumidor sigue con el siguiente: un
  mensaje malo no bloquea la partición.
- **Idempotencia**: Kafka entrega *al menos una vez*, así que audit y report ignoran un evento ya procesado (`eventId`).
- **Trazabilidad**: el `traceId` viaja en el envelope y en un header de Kafka, y aparece en cada línea de log (`[trace=...]`) de
  bookings, audit y report: se puede seguir una reserva de punta a punta.
- Ver lo que cayó en una DLT: Kafka UI → *Topics* → `bookings.events.DLT` → *Messages*, o `GET /api/kafka/topics/bookings.events.DLT/messages`.

## Administración

Tres formas equivalentes, de la más a la menos visual:

1. **Kafka UI** — http://localhost:8090
2. **`ms-campuslab-kafka-admin`** — API REST con rol ADMIN (Swagger en `:8087/swagger-ui.html`): crear, listar, describir, modificar
   configuración y particiones, eliminar tópicos; aprovisionar la topología; ver consumer groups con su lag, reiniciar offsets.
3. **Scripts** (`scripts/`, replicables y versionados). Se ejecutan dentro de un broker:

> En **Git Bash para Windows** anteponer `MSYS_NO_PATHCONV=1` (si no, `/scripts/...` se convierte en una ruta de Windows y falla); en PowerShell, CMD y Linux no hace falta.

```bash
docker exec campuslab-kafka-1 bash /scripts/inspect.sh                       # foto del clúster: brokers, tópicos, lag, particiones con problemas
docker exec campuslab-kafka-1 bash /scripts/topics.sh describe bookings.events
docker exec campuslab-kafka-1 bash /scripts/topics.sh alter bookings.events retention.ms=259200000
docker exec campuslab-kafka-1 bash /scripts/topics.sh partitions bookings.events 6
docker exec campuslab-kafka-1 bash /scripts/groups.sh describe audit-group
docker exec campuslab-kafka-1 bash /scripts/groups.sh reset report-group bookings.events earliest            # simulación
docker exec campuslab-kafka-1 bash /scripts/groups.sh reset report-group bookings.events earliest --execute  # (grupo sin consumidores)
```

## Pruebas

**Tolerancia a fallos** (con las apps y `inspect.sh` a mano):

```bash
docker compose stop kafka2        # cae un broker: el clúster sigue (RF=3, min.insync=2); las apps no se enteran
docker exec campuslab-kafka-1 bash /scripts/inspect.sh        # aparecen particiones "under-replicated"
docker compose start kafka2       # vuelve y se pone al día solo
docker compose stop kafka2 kafka3 # caen dos: las escrituras con acks=all se rechazan (NotEnoughReplicas), no se pierde nada
```

**Carga y tuning** (guía 3.3.2): `scripts/load-test.sh` compara el productor por defecto contra el ajustado
(`batch.size=32 KB`, `linger.ms=20`, `compression=snappy`, idempotencia) y deja un tópico con retención agresiva para ver cómo la
retención borra segmentos aunque nadie los haya leído.

**Lag** (guía 3.3.1): con carga en el tópico y un consumidor lento, `groups.sh describe <grupo>` muestra el lag creciendo; agregar una
instancia del servicio lo baja más rápido (hasta el número de particiones).

## Solución de problemas

| Síntoma | Causa probable |
|---|---|
| Las apps no arrancan con "factor de replicación mayor que brokers" | Kafka de desarrollo de 1 broker: `KAFKA_TOPIC_REPLICAS=1` |
| `NotEnoughReplicasException` al publicar | Hay menos réplicas sincronizadas que `min.insync.replicas` (¿un broker caído?) |
| `kafka-init` termina con error | Algún broker aún no estaba sano: `docker compose run --rm kafka-init` |
| Un consumidor "no recibe nada" | Grupo nuevo con `auto-offset-reset: earliest`: recibe desde el principio; si el grupo ya existía, continúa donde quedó |
| Una app en Docker no conecta | Dentro de la red docker se usa `kafka1:29092,...`, no `localhost` |
| Los `.sh` fallan con `$'\r'` | Finales de línea de Windows: `.gitattributes` fuerza LF; volver a clonar o `dos2unix` |

## En la nube (AWS)

El mismo `compose.yml` corre en una EC2 (`ec2-kafka`): ver [`aws/README.md`](aws/README.md) (despliegue, **acceso SSH**, costos y alcance de la alta disponibilidad) y
[`demo/`](demo/) para correr los microservicios en tu PC contra Kafka y la base de datos de AWS. La única diferencia con el uso local es `KAFKA_ADVERTISED_HOST`:
los brokers deben anunciar la IP pública (elástica) de la instancia en lugar de `localhost`, si no los clientes de fuera de AWS se conectan al bootstrap y luego no
pueden hablar con el broker líder de cada partición.

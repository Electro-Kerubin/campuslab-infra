# Base de datos en AWS (RDS PostgreSQL)

Una instancia **AWS RDS PostgreSQL 16** con las bases de los cuatro microservicios con persistencia. Cada servicio tiene **su propia base y su propio usuario**
(mínimo privilegio: es dueño solo de la suya y no puede entrar a las demás). Los servicios corren en tu PC (o en una EC2) y se conectan al endpoint de RDS con SSL.

| Servicio | Base | Usuario | Variables del servicio |
|---|---|---|---|
| `ms-campuslab-bookings` | `bookings_db` | `bookings` | `DB_HOST` `DB_PORT` `DB_NAME` `DB_USER` `DB_PASSWORD` |
| `ms-campuslab-catalog` | `catalog` | `catalog` | las mismas |
| `ms-campuslab-audit` | `audit_db` | `audit` | las mismas |
| `ms-campuslab-report` | `campuslab_report_db` | `report` | `DB_URL` `DB_USER` `DB_PASS` |

Las tablas las crea **Flyway** al arrancar cada servicio (`db/migration` de cada repo) y Hibernate solo valida (`ddl-auto: validate`); nada de `update` en la nube.
`ms-campuslab-notify` no usa base de datos.

## Archivos

| Script | Para qué sirve |
|---|---|
| `deploy-db.sh` | Crea el security group, el subnet group, la instancia RDS y las 4 bases con sus usuarios (idempotente, ~8 min) |
| `verify.sh` | Instancia disponible, SSL, cada servicio entra a su base y **solo** a la suya, tablas por base |
| `psql.sh` | `./psql.sh` (maestro) o `./psql.sh audit` (como el usuario de un servicio) sin instalar PostgreSQL (usa un contenedor) |
| `stop-db.sh` / `start-db.sh` | Apagar / encender (el endpoint no cambia) |
| `destroy-db.sh` | Borra la instancia y **todos los datos** (sin snapshot final), el subnet group y el security group |

Credenciales en `~/.campuslab-aws/postgres.env` (host, usuario maestro y una contraseña por servicio), **fuera del repositorio**. Los scripts de
`../../kafka/demo/` las leen de ahí y las pasan como variables de entorno al servicio; no se imprimen.

## Qué crea

| Recurso | Detalle |
|---|---|
| Instancia | `campuslab-db`, `db.t4g.micro`, PostgreSQL 16.x (el mismo mayor que el docker local), 20 GB gp3 **cifrado**, sin Multi-AZ, backup de 1 día |
| Acceso | `publicly-accessible`, pero el security group deja entrar **solo a tus IP /32** (puerto 5432) y RDS exige SSL (`rds.force_ssl`) |
| Usuario maestro | `campuslab_admin` (`admin` es palabra reservada). Solo para administrar; los servicios no lo usan |
| Región | `us-east-2` |

## Si no puedes conectarte

`Connection timed out` → tu IP cambió: `../../kafka/aws/my-ip.sh` (actualiza también este security group). `no pg_hba.conf entry ... no encryption` → falta SSL
(`sslmode=require`; el driver JDBC lo intenta por defecto).

## Costo (orientativo)

`db.t4g.micro` ≈ US$0,016/h (~US$12/mes encendida) + 20 GB ≈ US$2,3/mes. Detenida solo se paga el almacenamiento, pero **AWS la vuelve a encender sola a los 7 días**.

## Para producción

Multi-AZ, backups de más días, `deletion protection`, acceso solo desde la VPC de las aplicaciones (sin `publicly-accessible`) y contraseñas en AWS Secrets Manager.

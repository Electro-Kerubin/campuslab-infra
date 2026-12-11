# Datos de demostración (local)

`cargar_datos_demo.py` llena las bases **locales** (contenedor `campuslab-pg`) con datos para ver el frontend y los gráficos de Reportería con volumen:

| Base | Qué carga |
|---|---|
| `catalog_db` | 13 laboratorios (incluye 2 bibliotecas), ~50 equipos y ~30 insumos con stock; algunos insumos bajo el umbral de reposición |
| `bookings_db` | ~290 reservas de los últimos 30 días y la próxima semana, en todos los estados, con su historial y usuarios demo |
| `report_db` | lo que `ms-campuslab-report` habría calculado desde Kafka: métricas por hora, uso de recursos y tiempo de ciclo |
| `audit_db` | la línea de tiempo de auditoría de cada reserva |

Las reservas se insertan directo en la base, sin pasar por Kafka; por eso el script también escribe las tablas de `report_db` y `audit_db`. Sin eso, los gráficos de Reportería quedarían vacíos.

## Uso

Requisitos: Python 3 (solo librería estándar) y el contenedor `campuslab-pg` corriendo. No necesita `psql` local: lo ejecuta con `docker exec`.

```bash
python db/datos-demo/cargar_datos_demo.py           # borra la demo anterior y carga una nueva (fechas relativas a ahora)
python db/datos-demo/cargar_datos_demo.py --borrar  # solo borra la demo
```

Después, recarga el frontend (F5).

## Cómo se reconoce la demo

Al recargar se borran:
- los laboratorios con los nombres del script y sus recursos;
- las reservas sobre esos recursos;
- los usuarios con `external_id` `demo-*`;
- los eventos con `event_id` `demo-*`.

Tus otros datos no se tocan. **Ojo:** una reserva real hecha sobre un recurso demo también se borra.

## Limitación conocida

`ms-campuslab-report` no calcula `avg_cycle_minutes` por hora (queda `NULL`), así que con eventos reales el gráfico "Tiempo de Ciclo" de Reportería muestra 0. El script lo rellena para poder visualizarlo.

**No usar contra RDS ni otra base compartida:** apunta solo al contenedor local.

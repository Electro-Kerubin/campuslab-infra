"""
Carga datos de DEMOSTRACIÓN en las bases locales de CampusLab (contenedor campuslab-pg).

  python cargar_datos_demo.py            # borra la demo anterior y carga una nueva (fechas relativas a AHORA)
  python cargar_datos_demo.py --borrar   # solo borra la demo

Qué carga:
  catalog_db   ~13 laboratorios (incluye 2 bibliotecas), ~70 equipos e ~45 insumos, con stock y alertas de stock bajo.
  bookings_db  ~260 reservas de los últimos 30 días y de la próxima semana, en TODOS los estados, con su historial
               y usuarios demo (estudiantes, técnicos y un admin).
  report_db    lo que ms-report habría calculado desde Kafka (bookings.events y audit.timeline): hechos, métricas
               por hora, uso de recursos y tiempo de ciclo. Sin esto los gráficos de Reportería quedan vacíos, porque
               esas tablas solo se llenan con los eventos, y aquí las reservas se insertan directo en la base.
  audit_db     la línea de tiempo de auditoría de cada reserva.

Cómo se reconoce la demo (para poder borrarla sin tocar tus datos):
  laboratorios con los nombres de LABS, recursos de esos laboratorios, reservas sobre esos recursos,
  usuarios con external_id 'demo-*' y eventos con event_id 'demo-*'.
  Ojo: una reserva real hecha sobre un recurso demo también se borra al recargar.

Solo usa la librería estándar; ejecuta psql dentro del contenedor (docker exec), así que no requiere psql local.
"""

import json
import random
import subprocess
import sys
import uuid
from collections import defaultdict
from datetime import datetime, timedelta, timezone

CONTAINER = 'campuslab-pg'
DB_USER = 'campuslab'
SEED = 2026
TZ_LOCAL = datetime.now().astimezone().tzinfo  # hora del PC (Chile): las reservas se guardan en hora local
NOW = datetime.now().astimezone().replace(second=0, microsecond=0)


# ----------------------------------------------------------------------------------------------------------------
# Datos base
# ----------------------------------------------------------------------------------------------------------------

CATEGORIES = [
    ('Microscopía', 'Microscopios y lupas'),
    ('Computación', 'Notebooks, PCs, tablets y servidores'),
    ('Electrónica', 'Instrumentos y kits de electrónica'),
    ('Impresión 3D', 'Impresoras 3D y escáneres'),
    ('Medición', 'Balanzas, termómetros e instrumentos de medición'),
    ('Audiovisual', 'Cámaras, proyectores y audio'),
    ('Material bibliográfico', 'Libros, revistas y material de biblioteca'),
    ('Herramientas', 'Herramientas de taller'),
    ('Reactivos', 'Reactivos químicos'),
    ('Material de vidrio', 'Tubos, matraces y material de vidrio'),
    ('Protección personal', 'Guantes, mascarillas, lentes'),
    ('Filamentos y consumibles', 'Filamento, resina y otros consumibles'),
]

# (nombre, ubicación, capacidad, equipos [(nombre, categoría, total, marca, modelo)], insumos [(nombre, categoría, unidad, total, umbral)])
LABS = [
    ('Laboratorio de Química Analítica', 'Edificio A, Piso 1', 30,
     [('Balanza analítica Ohaus', 'Medición', 4, 'Ohaus', 'Explorer EX224'),
      ('Espectrofotómetro UV-Vis', 'Medición', 2, 'Shimadzu', 'UV-1900i'),
      ('Termómetro digital de laboratorio', 'Medición', 8, 'Hanna', 'HI98509'),
      ('Campana de extracción portátil', 'Herramientas', 2, 'Labconco', 'Protector XStream')],
     [('Ácido clorhídrico 37%', 'Reactivos', 'L', 20, 5),
      ('Matraz Erlenmeyer 250 mL', 'Material de vidrio', 'unidad', 60, 15),
      ('Guantes de nitrilo talla M', 'Protección personal', 'caja', 40, 10),
      ('Pipeta Pasteur desechable', 'Material de vidrio', 'caja', 25, 6)]),
    ('Laboratorio de Química Orgánica', 'Edificio A, Piso 2', 28,
     [('Rotavapor', 'Medición', 2, 'Büchi', 'R-300'),
      ('Placa calefactora con agitador', 'Medición', 6, 'IKA', 'C-MAG HS 7'),
      ('Balanza de precisión', 'Medición', 3, 'Sartorius', 'Entris II')],
     [('Etanol absoluto', 'Reactivos', 'L', 30, 8),
      ('Tubos de ensayo 16x150', 'Material de vidrio', 'caja', 30, 8),
      ('Lentes de seguridad', 'Protección personal', 'unidad', 35, 10)]),
    ('Laboratorio de Biología Molecular', 'Edificio B, Piso 2', 24,
     [('Microscopio óptico Zeiss', 'Microscopía', 10, 'Zeiss', 'Primostar 3'),
      ('Termociclador PCR', 'Medición', 2, 'Bio-Rad', 'T100'),
      ('Centrífuga refrigerada', 'Medición', 2, 'Eppendorf', '5425 R'),
      ('Micropipeta 100-1000 µL', 'Medición', 12, 'Eppendorf', 'Research plus')],
     [('Puntas para micropipeta 1000 µL', 'Material de vidrio', 'caja', 50, 12),
      ('Agarosa grado biología molecular', 'Reactivos', 'g', 500, 100),
      ('Gradilla para tubos', 'Material de vidrio', 'unidad', 20, 5)]),
    ('Laboratorio de Microbiología', 'Edificio B, Piso 3', 20,
     [('Microscopio de fluorescencia', 'Microscopía', 2, 'Olympus', 'BX53'),
      ('Incubadora bacteriológica', 'Medición', 3, 'Memmert', 'IN55'),
      ('Autoclave vertical', 'Herramientas', 1, 'Tuttnauer', '3870ELV')],
     [('Placas Petri estériles', 'Material de vidrio', 'paquete', 40, 10),
      ('Agar nutritivo', 'Reactivos', 'g', 1000, 250),
      ('Mascarillas N95', 'Protección personal', 'caja', 15, 5)]),
    ('Laboratorio de Física Aplicada', 'Edificio C, Piso 1', 32,
     [('Osciloscopio digital Rigol', 'Electrónica', 8, 'Rigol', 'DS1054Z'),
      ('Generador de funciones', 'Electrónica', 6, 'Siglent', 'SDG1032X'),
      ('Kit de óptica láser', 'Medición', 4, 'Pasco', 'OS-8515C'),
      ('Electroimán de laboratorio', 'Medición', 2, 'Pasco', 'EM-8641')],
     [('Cables banana-banana', 'Electrónica', 'unidad', 60, 15),
      ('Pilas AA recargables', 'Electrónica', 'unidad', 40, 12)]),
    ('Laboratorio de Electrónica', 'Edificio D, Piso 2', 26,
     [('Multímetro digital Fluke', 'Electrónica', 15, 'Fluke', '117'),
      ('Fuente de poder regulada', 'Electrónica', 10, 'Rigol', 'DP832'),
      ('Estación de soldadura', 'Herramientas', 8, 'Hakko', 'FX-888D'),
      ('Osciloscopio de 4 canales', 'Electrónica', 4, 'Keysight', 'DSOX1204G')],
     [('Protoboard 830 puntos', 'Electrónica', 'unidad', 50, 15),
      ('Resistencias surtidas', 'Electrónica', 'kit', 30, 8),
      ('Estaño para soldar 0,8 mm', 'Herramientas', 'rollo', 12, 4)]),
    ('Laboratorio de Robótica e IoT', 'Edificio D, Piso 3', 20,
     [('Kit Arduino Uno', 'Electrónica', 20, 'Arduino', 'Uno R4'),
      ('Raspberry Pi 5', 'Computación', 12, 'Raspberry Pi', '5 8GB'),
      ('Brazo robótico educativo', 'Electrónica', 3, 'uFactory', 'xArm Lite 6'),
      ('Kit de sensores ESP32', 'Electrónica', 10, 'Espressif', 'DevKitC')],
     [('Cables jumper macho-hembra', 'Electrónica', 'paquete', 40, 10),
      ('Servomotores SG90', 'Electrónica', 'unidad', 30, 10)]),
    ('Laboratorio de Computación 1', 'Edificio E, Piso 1', 40,
     [('Notebook Lenovo ThinkPad', 'Computación', 25, 'Lenovo', 'T14 Gen 4'),
      ('Monitor 27" 4K', 'Computación', 10, 'Dell', 'U2723QE'),
      ('Tablet iPad para diseño', 'Computación', 8, 'Apple', 'iPad Air')],
     [('Mouse USB', 'Computación', 'unidad', 30, 8),
      ('Adaptador HDMI a USB-C', 'Computación', 'unidad', 20, 6)]),
    ('Laboratorio de Redes y Telecomunicaciones', 'Edificio E, Piso 2', 30,
     [('Router Cisco ISR', 'Computación', 8, 'Cisco', 'ISR 1100'),
      ('Switch Cisco Catalyst', 'Computación', 10, 'Cisco', 'Catalyst 9200'),
      ('Servidor de rack', 'Computación', 2, 'Dell', 'PowerEdge R650'),
      ('Analizador de redes Wi-Fi', 'Electrónica', 3, 'NetAlly', 'AirCheck G3')],
     [('Cable UTP Cat6', 'Computación', 'm', 300, 60),
      ('Conectores RJ45', 'Computación', 'caja', 20, 5)]),
    ('Taller de Fabricación Digital (Maker)', 'Edificio F, Piso 1', 18,
     [('Impresora 3D Ultimaker', 'Impresión 3D', 5, 'Ultimaker', 'S5'),
      ('Impresora 3D de resina', 'Impresión 3D', 2, 'Formlabs', 'Form 3+'),
      ('Cortadora láser CO2', 'Herramientas', 1, 'Trotec', 'Speedy 100'),
      ('Taladro de banco', 'Herramientas', 2, 'Bosch', 'PBD 40'),
      ('Escáner 3D portátil', 'Impresión 3D', 2, 'Creality', 'CR-Scan Ferret')],
     [('Filamento PLA 1,75 mm', 'Filamentos y consumibles', 'rollo', 25, 6),
      ('Resina estándar gris', 'Filamentos y consumibles', 'L', 8, 3),
      ('Planchas de MDF 3 mm', 'Herramientas', 'unidad', 40, 10)]),
    ('Estudio Audiovisual', 'Edificio G, Piso 1', 15,
     [('Cámara mirrorless Sony', 'Audiovisual', 4, 'Sony', 'A7 IV'),
      ('Proyector Epson', 'Audiovisual', 6, 'Epson', 'EB-L210W'),
      ('Audífonos de estudio', 'Audiovisual', 8, 'Audio-Technica', 'ATH-M50x'),
      ('Kit de iluminación LED', 'Audiovisual', 3, 'Godox', 'SL60W')],
     [('Tarjetas SD 128 GB', 'Audiovisual', 'unidad', 15, 5),
      ('Baterías para cámara', 'Audiovisual', 'unidad', 12, 4)]),
    ('Biblioteca Central', 'Edificio Central, Piso 1', 120,
     [('Libro Cálculo (Stewart)', 'Material bibliográfico', 12, 'Cengage', '9ª edición'),
      ('Libro Química General (Chang)', 'Material bibliográfico', 10, 'McGraw-Hill', '13ª edición'),
      ('Libro Física Universitaria (Sears)', 'Material bibliográfico', 10, 'Pearson', '14ª edición'),
      ('Notebook de préstamo', 'Computación', 20, 'HP', 'ProBook 440'),
      ('Calculadora científica', 'Medición', 25, 'Casio', 'fx-991LA')],
     [('Revistas científicas (colección)', 'Material bibliográfico', 'ejemplar', 60, 15),
      ('Audífonos desechables', 'Audiovisual', 'unidad', 50, 15)]),
    ('Biblioteca de Ingeniería', 'Edificio E, Piso 3', 60,
     [('Libro Circuitos Eléctricos (Dorf)', 'Material bibliográfico', 6, 'Alfaomega', '9ª edición'),
      ('Libro Redes de Computadoras (Tanenbaum)', 'Material bibliográfico', 6, 'Pearson', '6ª edición'),
      ('Manual de Arduino', 'Material bibliográfico', 8, "O'Reilly", '3ª edición'),
      ('Tablet de lectura', 'Computación', 10, 'Samsung', 'Galaxy Tab S9')],
     [('Diccionario técnico inglés-español', 'Material bibliográfico', 'ejemplar', 15, 4)]),
]

STUDENTS = [
    'maria.gonzalez', 'carlos.ruiz', 'ana.torres', 'pedro.silva', 'laura.mendez', 'jorge.pinto', 'camila.rojas',
    'diego.munoz', 'valentina.diaz', 'matias.soto', 'fernanda.vargas', 'sebastian.reyes', 'javiera.castro',
    'nicolas.fuentes', 'antonia.morales', 'benjamin.herrera', 'isidora.nunez', 'tomas.espinoza', 'catalina.flores',
    'joaquin.araya', 'martina.sepulveda', 'vicente.contreras', 'florencia.medina', 'agustin.carrasco',
]
STAFF = [('tecnico.lab1', 'TECNICO'), ('tecnico.lab2', 'TECNICO'), ('tecnico.lab3', 'TECNICO'),
         ('admin.campuslab', 'ADMIN')]
PURPOSES = [
    'Práctica de laboratorio', 'Proyecto de título', 'Taller de nivelación', 'Evaluación práctica',
    'Investigación de ramo', 'Prototipo para feria', 'Clase demostrativa', 'Estudio grupal',
    'Medición para informe', 'Ayudantía', 'Preparación de examen', 'Proyecto integrado',
]
EVENT_CODE = {'SOLICITADA': 1, 'APROBADA': 2, 'EN_PREPARACION': 3, 'EN_USO': 4, 'DEVUELTA': 5, 'CANCELADA': 6}


# ----------------------------------------------------------------------------------------------------------------
# Utilidades
# ----------------------------------------------------------------------------------------------------------------

def psql(db, sql):
    """Ejecuta SQL en una base del contenedor y devuelve las filas (separadas por |)."""
    result = subprocess.run(
        ['docker', 'exec', '-i', CONTAINER, 'psql', '-U', DB_USER, '-d', db, '-v', 'ON_ERROR_STOP=1', '-qAt'],
        input=sql, capture_output=True, text=True, encoding='utf-8',
    )
    if result.returncode != 0:
        sys.exit(f'Error en {db}:\n{result.stderr}')
    return [line.split('|') for line in result.stdout.splitlines() if line.strip()]


def q(value):
    """Literal SQL."""
    if value is None:
        return 'NULL'
    if isinstance(value, (int, float)):
        return str(value)
    if isinstance(value, datetime):
        return f"'{value.isoformat()}'"
    return "'" + str(value).replace("'", "''") + "'"


def local_naive(dt):
    """bookings usa TIMESTAMP sin zona, en hora local."""
    return q(dt.astimezone(TZ_LOCAL).replace(tzinfo=None))


def ids_list(ids):
    return ','.join(str(i) for i in ids) or 'NULL'


# ----------------------------------------------------------------------------------------------------------------
# Borrado
# ----------------------------------------------------------------------------------------------------------------

def borrar():
    lab_names = ','.join(q(name) for name, *_ in LABS)
    lab_ids = [int(r[0]) for r in psql('catalog_db', f'SELECT id FROM labs WHERE name IN ({lab_names});')]
    resource_ids = [int(r[0]) for r in psql(
        'catalog_db', f'SELECT id FROM resources WHERE lab_id IN ({ids_list(lab_ids)});')]
    booking_ids = [int(r[0]) for r in psql(
        'bookings_db', f'SELECT id FROM bookings WHERE resource_id IN ({ids_list(resource_ids)});')]

    psql('audit_db', "DELETE FROM audit_events WHERE event_id LIKE 'demo-%';")
    psql('report_db', f"""
        DELETE FROM booking_event_resources WHERE booking_event_fact_id IN
            (SELECT id FROM booking_event_facts WHERE event_id LIKE 'demo-%');
        DELETE FROM booking_event_facts WHERE event_id LIKE 'demo-%';
        DELETE FROM booking_hourly_metrics WHERE lab_id IN ({ids_list(lab_ids)});
        DELETE FROM resource_usage_metrics WHERE resource_id IN ({ids_list(resource_ids)});
        DELETE FROM booking_cycle_metrics WHERE booking_id IN ({ids_list(booking_ids)});
    """)
    psql('bookings_db', f"""
        DELETE FROM bookings WHERE id IN ({ids_list(booking_ids)});
        DELETE FROM booking_status_history WHERE changed_by IN (SELECT id FROM app_users WHERE external_id LIKE 'demo-%');
        DELETE FROM app_users WHERE external_id LIKE 'demo-%';
    """)
    psql('catalog_db', f"""
        DELETE FROM resource_stock_movements WHERE resource_id IN ({ids_list(resource_ids)});
        DELETE FROM resources WHERE id IN ({ids_list(resource_ids)});
        DELETE FROM labs WHERE id IN ({ids_list(lab_ids)});
    """)
    print(f'Demo anterior borrada: {len(lab_ids)} labs, {len(resource_ids)} recursos, {len(booking_ids)} reservas.')


# ----------------------------------------------------------------------------------------------------------------
# Generación
# ----------------------------------------------------------------------------------------------------------------

def cargar_catalogo():
    cats = ',\n'.join(f'({q(n)}, {q(d)})' for n, d in CATEGORIES)
    psql('catalog_db', f'INSERT INTO resource_categories (name, description) VALUES {cats} ON CONFLICT (name) DO NOTHING;')
    category_id = {name: int(i) for i, name in psql('catalog_db', 'SELECT id, name FROM resource_categories;')}

    labs_sql = ',\n'.join(f'({q(n)}, {q(loc)}, {cap})' for n, loc, cap, *_ in LABS)
    lab_rows = psql('catalog_db', f'INSERT INTO labs (name, location, capacity) VALUES {labs_sql} RETURNING id, name;')
    lab_id = {name: int(i) for i, name in lab_rows}

    resources = []  # dicts con todo lo necesario para stock y reservas
    values = []
    for name, _, _, equipment, supplies in LABS:
        for eq_name, cat, total, brand, model in equipment:
            resources.append(dict(lab=name, name=eq_name, type='EQUIPO', cat=cat, total=total, brand=brand, model=model))
        for sup_name, cat, unit, total, threshold in supplies:
            resources.append(dict(lab=name, name=sup_name, type='INSUMO', cat=cat, unit=unit, total=total,
                                  threshold=threshold))
    for r in resources:
        r['lab_id'] = lab_id[r['lab']]
        values.append(f"({r['lab_id']}, {category_id[r['cat']]}, {q(r['name'])}, {q(r['type'])})")
    rows = psql('catalog_db', 'INSERT INTO resources (lab_id, category_id, name, resource_type) VALUES '
                + ',\n'.join(values) + ' RETURNING id, lab_id, name;')
    by_key = {(int(lab), name): int(i) for i, lab, name in rows}
    for r in resources:
        r['id'] = by_key[(r['lab_id'], r['name'])]
    print(f'Catálogo: {len(lab_id)} laboratorios, {sum(r["type"] == "EQUIPO" for r in resources)} equipos, '
          f'{sum(r["type"] == "INSUMO" for r in resources)} insumos.')
    return resources


def horario(dt):
    """Lleva una fecha al horario del campus (08:00 a 19:00, en bloques de 30 min)."""
    dt = dt.astimezone(TZ_LOCAL)
    hour = min(max(dt.hour, 8), 19)
    return dt.replace(hour=hour, minute=0 if dt.minute < 30 else 30, second=0, microsecond=0)


def generar_reservas(rng, resources):
    # Unos recursos son mucho más populares que otros: así "Recursos más usados" tiene un ranking claro
    weights = [rng.paretovariate(1.3) for _ in resources]
    bookings = []

    def nueva(created, start):
        res = rng.choices(resources, weights)[0]
        duration = timedelta(minutes=rng.choice([60, 90, 120, 120, 180]))
        bookings.append(dict(resource=res, created=created, start=start, end=start + duration,
                             student=rng.choice(STUDENTS), purpose=rng.choice(PURPOSES),
                             qty=1 if res['type'] == 'EQUIPO' else rng.randint(1, 5)))

    # 1) Histórico de 30 días (más actividad hacia hoy)
    for _ in range(170):
        days_ago = 30 * rng.random() ** 1.6
        created = NOW - timedelta(days=days_ago, minutes=rng.randint(0, 59))
        start = horario(created + timedelta(hours=rng.randint(3, 96)))
        nueva(created, start)
    # 2) Reservas que se usan en las últimas 24 h (gráfico de uso por hora del Dashboard)
    for _ in range(40):
        start = horario(NOW - timedelta(hours=rng.uniform(0, 23)))
        if start > NOW:
            start -= timedelta(hours=2)
        created = start - timedelta(hours=rng.randint(6, 96))
        nueva(created, start)
    # 3) Solicitudes de las últimas 24 h (gráfico "Reservas por hora" de Reportería)
    for _ in range(55):
        created = NOW - timedelta(hours=rng.uniform(0, 23.5))
        start = horario(created + timedelta(hours=rng.randint(4, 120)))
        if start <= NOW:
            start = horario(NOW + timedelta(days=1))
        nueva(created, start)
    # 4) Próxima semana (algunas recién llegadas)
    for _ in range(25):
        created = NOW - timedelta(days=rng.uniform(0, 4))
        start = horario(NOW + timedelta(days=rng.uniform(0.3, 7)))
        nueva(created, start)

    for b in bookings:
        b['events'] = linea_de_tiempo(rng, b)
        b['status'] = b['events'][-1][0]
        b['updated'] = b['events'][-1][1]
    bookings.sort(key=lambda b: b['created'])
    return bookings


def linea_de_tiempo(rng, b):
    """Eventos (estado, instante) coherentes con la máquina de estados y con la hora actual."""
    created, start, end = b['created'], b['start'], b['end']
    cancel = rng.random() < 0.13
    if end <= NOW:
        path = ['SOLICITADA', 'CANCELADA'] if cancel else \
            ['SOLICITADA', 'APROBADA', 'EN_PREPARACION', 'EN_USO', 'DEVUELTA']
        if not cancel and rng.random() < 0.05:  # algunas quedan sin devolver a tiempo
            path = path[:-1]
    elif start <= NOW:
        path = ['SOLICITADA', 'APROBADA', 'EN_PREPARACION', 'EN_USO']
    else:
        hours_left = (start - NOW).total_seconds() / 3600
        if cancel:
            path = ['SOLICITADA', 'CANCELADA'] if rng.random() < 0.6 else ['SOLICITADA', 'APROBADA', 'CANCELADA']
        elif hours_left < 12:
            path = rng.choice([['SOLICITADA', 'APROBADA', 'EN_PREPARACION'], ['SOLICITADA', 'APROBADA'],
                               ['SOLICITADA']])
        else:
            path = ['SOLICITADA'] if rng.random() < 0.5 else ['SOLICITADA', 'APROBADA']

    planned = {
        'SOLICITADA': created,
        'APROBADA': created + timedelta(minutes=rng.randint(10, 300)),
        'EN_PREPARACION': start - timedelta(minutes=rng.randint(20, 60)),
        'EN_USO': start + timedelta(minutes=rng.randint(0, 10)),
        'DEVUELTA': end + timedelta(minutes=rng.randint(-15, 25)),
    }
    events, last = [], None
    for status in path:
        if status == 'CANCELADA':
            limit = min(start, NOW)
            at = last + (limit - last) * rng.uniform(0.2, 0.9) if limit > last else last
        else:
            at = planned[status]
        if last is not None and at <= last:
            at = last + timedelta(minutes=rng.randint(1, 15))
        at = min(at, NOW - timedelta(minutes=1)) if status != 'SOLICITADA' else at
        if last is not None and at <= last:
            at = last + timedelta(seconds=30)
        events.append((status, at))
        last = at
    return events


def cargar_usuarios():
    values = [f"('demo-{s}', '{s}@duocuc.cl', {q(s.replace('.', ' ').title())}, 'ESTUDIANTE')" for s in STUDENTS]
    values += [f"('demo-{s}', '{s}@duocuc.cl', {q(s.replace('.', ' ').title())}, '{role}')" for s, role in STAFF]
    rows = psql('bookings_db', 'INSERT INTO app_users (external_id, email, full_name, role) VALUES '
                + ',\n'.join(values) + ' RETURNING id, email, role;')
    return {email.split('@')[0]: (int(i), role) for i, email, role in rows}


def cargar_reservas(rng, bookings, users):
    rows = psql('bookings_db', 'INSERT INTO bookings (resource_id, student_email, student_name, purpose, start_time, end_time, status, '
                'created_at, updated_at) VALUES ' + ',\n'.join(
                    f"({b['resource']['id']}, '{b['student']}@duocuc.cl', {q(b['student'].replace('.', ' ').title())}, {q(b['purpose'])}, {local_naive(b['start'])}, "
                    f"{local_naive(b['end'])}, '{b['status']}', {local_naive(b['created'])}, {local_naive(b['updated'])})"
                    for b in bookings) + ' RETURNING id;')
    for b, (booking_id,) in zip(bookings, rows):
        b['id'] = int(booking_id)

    staff = [u for u, (_, role) in users.items() if role in ('TECNICO', 'ADMIN')]
    items, history = [], []
    for b in bookings:
        items.append(f"({b['id']}, {b['resource']['id']}, '{b['resource']['type']}', {b['qty']})")
        for status, at in b['events']:
            actor = b['student'] if status == 'SOLICITADA' or (status == 'CANCELADA' and rng.random() < 0.6) \
                else rng.choice(staff)
            b.setdefault('actors', []).append(actor)
            history.append(f"({b['id']}, '{status}', {users[actor][0]}, {q(at)}, NULL)")
    psql('bookings_db',
         'INSERT INTO booking_items (booking_id, resource_id, resource_type, quantity) VALUES ' + ',\n'.join(items) + ';\n'
         'INSERT INTO booking_status_history (booking_id, status, changed_by, changed_at, comment) VALUES '
         + ',\n'.join(history) + ';')
    counts = defaultdict(int)
    for b in bookings:
        counts[b['status']] += 1
    print(f'Reservas: {len(bookings)} -> ' + ', '.join(f'{s} {n}' for s, n in sorted(counts.items())))


def cargar_stock(rng, resources, bookings):
    """Stock coherente: lo reservado y activo descuenta disponibilidad; algunos insumos quedan bajo el umbral."""
    active = defaultdict(int)
    for b in bookings:
        if b['status'] in ('APROBADA', 'EN_PREPARACION', 'EN_USO'):
            active[b['resource']['id']] += b['qty']
    sql = []
    for r in resources:
        if r['type'] == 'EQUIPO':
            total = r['total']
            available = max(total - active[r['id']], 0)
            threshold = max(total // 5, 0)
            status = 'EN_USO' if available == 0 else ('MANTENIMIENTO' if rng.random() < 0.08 else 'DISPONIBLE')
            sql.append(f"INSERT INTO equipment_details (resource_id, brand, model, serial_number) VALUES "
                       f"({r['id']}, {q(r['brand'])}, {q(r['model'])}, 'DEMO-{r['id']:04d}');")
        else:
            total = r['total']
            low = rng.random() < 0.25
            available = rng.randint(0, r['threshold']) if low else rng.randint(r['threshold'] + 1, total)
            threshold = r['threshold']
            status = 'DISPONIBLE'
            sql.append(f"INSERT INTO supply_details (resource_id, unit_of_measure) VALUES ({r['id']}, {q(r['unit'])});")
        sql.append(f"INSERT INTO resource_stock (resource_id, quantity_total, quantity_available, reorder_threshold) "
                   f"VALUES ({r['id']}, {total}, {available}, {threshold});")
        sql.append(f"UPDATE resources SET status = '{status}' WHERE id = {r['id']};")
    psql('catalog_db', '\n'.join(sql))


def cargar_auditoria_y_reportes(bookings, users):
    """Lo que audit y report habrían guardado al consumir bookings.events y audit.timeline."""
    audit, report = [], []
    hourly = defaultdict(lambda: [0, []])  # (lab, hora UTC) -> [solicitudes, ciclos de las devueltas en esa hora]
    usage = defaultdict(int)  # (recurso, día UTC) -> usos
    cycles = []
    for b in bookings:
        res = b['resource']
        for (status, at), actor in zip(b['events'], b['actors']):
            event_id = f'demo-{uuid.uuid4()}'
            trace = uuid.uuid4().hex
            details = json.dumps({'status': status, 'startTime': b['start'].astimezone(TZ_LOCAL).strftime('%Y-%m-%dT%H:%M'),
                                  'endTime': b['end'].astimezone(TZ_LOCAL).strftime('%Y-%m-%dT%H:%M'),
                                  'studentEmail': f"{b['student']}@duocuc.cl"}, ensure_ascii=False)
            audit.append(f"({q(event_id)}, {EVENT_CODE[status]}, {b['id']}, {users[actor][0]}, '{users[actor][1]}', "
                         f"{q(at)}, '{trace}', '{trace}', 'bookings.events', {q(details)}::jsonb, {q(at + timedelta(seconds=1))})")
            report.append(f"WITH f AS (INSERT INTO booking_event_facts (event_id, booking_id, lab_id, status, occurred_at, "
                          f"received_at) VALUES ({q(event_id)}, {b['id']}, {res['lab_id']}, '{status}', {q(at)}, "
                          f"{q(at + timedelta(seconds=1))}) RETURNING id) INSERT INTO booking_event_resources "
                          f"(booking_event_fact_id, resource_id, quantity) SELECT id, {res['id']}, {b['qty']} FROM f;")
            utc = at.astimezone(timezone.utc)
            if status == 'SOLICITADA':
                hourly[(res['lab_id'], utc.replace(minute=0))][0] += 1
            if status == 'EN_USO':
                # Igual que ms-report: un uso por reserva al pasar a EN_USO, en el día de Chile (hora del PC)
                local = at.astimezone(TZ_LOCAL)
                usage[(res['id'], local.replace(hour=0, minute=0, second=0, microsecond=0))] += b['qty']

        first, last = b['events'][0][1], b['events'][-1][1]
        cycle = round((last - first).total_seconds() / 60, 2) if b['status'] == 'DEVUELTA' else None
        if cycle is not None:
            hourly[(res['lab_id'], last.astimezone(timezone.utc).replace(minute=0))][1].append(cycle)
        cycles.append(f"({b['id']}, {res['id']}, '{b['status']}', {q(first)}, {q(last)}, {len(b['events'])}, "
                      f"{q(cycle)}, {q(NOW)})")

    psql('audit_db', 'INSERT INTO audit_events (event_id, event_type_id, booking_id, actor_user_id, actor_role, '
         'occurred_at, trace_id, correlation_id, source_topic, details, received_at) VALUES ' + ',\n'.join(audit) + ';')

    # ms-report no calcula avg_cycle_minutes por hora (queda NULL); aquí se rellena con el ciclo promedio de las
    # reservas devueltas en esa hora, para que el gráfico "Tiempo de Ciclo" muestre algo.
    hourly_sql = ',\n'.join(
        f"({lab}, {q(hour)}, {count}, {q(round(sum(cs) / len(cs), 2)) if cs else 'NULL'})"
        for (lab, hour), (count, cs) in hourly.items())
    usage_sql = ',\n'.join(f"({rid}, {q(day)}, {q(day + timedelta(days=1))}, {n}, 0)" for (rid, day), n in usage.items())
    psql('report_db', '\n'.join(report) + f"""
        INSERT INTO booking_hourly_metrics (lab_id, bucket_hour, bookings_count, avg_cycle_minutes) VALUES {hourly_sql};
        INSERT INTO resource_usage_metrics (resource_id, period_start, period_end, usage_count, total_duration_minutes)
            VALUES {usage_sql};
        INSERT INTO booking_cycle_metrics (booking_id, resource_id, last_status, first_event_at, last_event_at,
            event_count, cycle_minutes, updated_at) VALUES {','.join(cycles)};
    """)
    print(f'Auditoría: {len(audit)} eventos. Reportes: {len(hourly)} métricas por hora, {len(usage)} de uso, '
          f'{len(cycles)} ciclos.')


def main():
    borrar()
    if '--borrar' in sys.argv:
        return
    rng = random.Random(SEED)
    resources = cargar_catalogo()
    bookings = generar_reservas(rng, resources)
    users = cargar_usuarios()
    cargar_reservas(rng, bookings, users)
    cargar_stock(rng, resources, bookings)
    cargar_auditoria_y_reportes(bookings, users)
    print('Listo. Recarga el frontend (F5) para ver los datos.')


if __name__ == '__main__':
    main()

#!/usr/bin/env python3
"""Build OBDVektor's offline catalog from official EPA and NHTSA public datasets.

Usage:
  python3 scripts/import-vehicle-data.py --epa /path/vehicles.csv.zip \
    --vpic /path/vPICList_lite_2026_11.plain.zip

The importer reads data only. It never executes SQL from the source archive.
"""
import argparse
import csv
import hashlib
import gzip
import unicodedata
import io
import json
from pathlib import Path
import re
import sqlite3
import zipfile

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_OUTPUT = ROOT / 'Sources/ApexCore/Resources/VehicleCatalog.sqlite'
SELECTED_ELEMENTS = {5, 9, 10, 13, 15, 18, 21, 24, 28, 31, 34, 37, 38, 60, 63, 64, 75, 76, 126} | {
    14, 25, 33, 36, 40, 41, 42, 55, 56, 61, 62, 65, 67, 69, 77, 79, 86, 99, 100, 104, 107, 119, 120, 135, 136, 139, 146, 170, 172, 174, 176, 177, 179, 180
}
LOOKUP_TABLES = {'abs', 'adaptivedrivingbeam', 'airbaglocations', 'airbaglocfront', 'airbaglocknee', 'autoreversesystem', 'bodystyle', 'brakesystem', 'can_aacn', 'country', 'daytimerunninglight', 'destinationmarket', 'drivetype', 'dynamicbrakesupport', 'ecs', 'electrificationlevel', 'engineconfiguration', 'fueldeliverytype', 'fueltype', 'grossvehicleweightrating', 'keylessignition', 'model', 'rearvisibilitycamera', 'seatbeltsall', 'semiautomaticheadlampbeamswitching', 'steering', 'tractioncontrol', 'transmission', 'turbo', 'valvetraindesign', 'wheelbasetype'}
OTHER_TABLES = {'element', 'wmi', 'wmi_make', 'wmi_vinschema', 'vinschema', 'make', 'make_model', 'manufacturer', 'pattern'}
VW_PROFILE = 'https://www.volkswagen-newsroom.com/en/vehicle-data-phaeton-profile-19708'
VW_ENGINES = 'https://www.volkswagen-newsroom.com/en/engine-versions-phaeton-profile-19709'
VW_HISTORY = 'https://www.volkswagen-newsroom.com/en/phaeton-20022016-19707'
VW_BODY = 'https://www.volkswagen-newsroom.com/en/the-new-phaeton-international-driving-presentation-in-sanya-china-3029'


def pg_value(value):
    if value == r'\N':
        return None
    # PostgreSQL COPY text uses backslash escapes, not SQL quoted strings.
    return re.sub(r'\\([\\tnr])', lambda m: {'\\': '\\', 't': '\t', 'n': '\n', 'r': '\r'}[m[1]], value)


def import_vpic(db, archive):
    selected = LOOKUP_TABLES | OTHER_TABLES
    lookup = {}
    elements = {}
    count = {}
    pending = []
    table = None
    with zipfile.ZipFile(archive) as source:
        names = [name for name in source.namelist() if name.endswith('.sql')]
        if len(names) != 1:
            raise ValueError('Expected exactly one PostgreSQL SQL file')
        with io.TextIOWrapper(source.open(names[0]), encoding='utf-8-sig') as lines:
            for line in lines:
                if line.startswith('COPY vpic.'):
                    table = line.split(' ')[1].split('.')[1]
                    continue
                if line.rstrip('\r\n') == r'\.':
                    if pending:
                        db.executemany('INSERT INTO vin_pattern VALUES (?,?,?,?,?,?,?)', pending)
                        pending.clear()
                    table = None
                    continue
                if table not in selected:
                    continue
                row = [pg_value(value) for value in line.rstrip('\r\n').split('\t')]
                count[table] = count.get(table, 0) + 1
                if table in LOOKUP_TABLES:
                    lookup.setdefault(table, {})[row[0]] = row[1]
                if table == 'element':
                    elements[int(row[0])] = (row[1], row[3].lower() if row[3] else None, row[5] == 't', row[11])
                elif table == 'make':
                    db.execute('INSERT INTO vin_make VALUES (?,?)', row[:2])
                elif table == 'make_model':
                    db.execute('INSERT INTO vin_make_model VALUES (?,?)', row[1:3])
                elif table == 'manufacturer':
                    db.execute('INSERT INTO vin_manufacturer VALUES (?,?)', row[:2])
                elif table == 'wmi':
                    db.execute('INSERT INTO vin_wmi VALUES (?,?,?,?,?,?,?,?)', [row[0], row[1], row[2], row[3], row[4], row[7], row[8], row[9]])
                elif table == 'wmi_make':
                    db.execute('INSERT INTO vin_wmi_make VALUES (?,?)', row[:2])
                elif table == 'wmi_vinschema':
                    db.execute('INSERT INTO vin_wmi_schema VALUES (?,?,?,?)', row[1:5])
                elif table == 'vinschema':
                    db.execute('INSERT INTO vin_schema VALUES (?,?,?)', [row[0], row[1], 1 if row[5] == 't' else 0])
                elif table == 'pattern':
                    element = int(row[3])
                    if element not in SELECTED_ELEMENTS or not row[2] or '#' in row[2] or row[4] is None:
                        continue
                    definition = elements.get(element)
                    if not definition or definition[2] or definition[3] is None:
                        continue
                    value = row[4]
                    if definition[1]:
                        value = lookup.get(definition[1], {}).get(value)
                    if not value:
                        continue
                    keys = row[2].upper().replace('1-A', '1A')
                    # Reject syntax outside the official fixed-position wildcard grammar.
                    if not re.fullmatch(r'[A-Z0-9*|\[\]^\-]+', keys):
                        continue
                    pending.append((int(row[0]), int(row[1]), keys, element, row[4], value, row[6] or row[5] or ''))
                    if len(pending) >= 5000:
                        db.executemany('INSERT INTO vin_pattern VALUES (?,?,?,?,?,?,?)', pending)
                        pending.clear()
    for table, rows in lookup.items():
        db.executemany('INSERT INTO vin_lookup VALUES (?,?,?)', [(table, key, value) for key, value in rows.items()])
    return count


def import_epa(db, archive):
    count = 0
    with zipfile.ZipFile(archive) as source:
        with io.TextIOWrapper(source.open('vehicles.csv'), encoding='utf-8-sig') as text:
            for row in csv.DictReader(text):
                displacement = row['displ']
                cylinders = row['cylinders']
                engine_parts = []
                if displacement and displacement != 'NA':
                    engine_parts.append(f'{float(displacement):g} L')
                if cylinders and cylinders != 'NA':
                    engine_parts.append(f'{int(cylinders)} cylinders')
                if row.get('tCharger') == 'T':
                    engine_parts.append('Turbo')
                if row.get('sCharger') == 'S':
                    engine_parts.append('Supercharged')
                if row.get('atvType'):
                    engine_parts.append(row['atvType'])
                if row.get('evMotor'):
                    engine_parts.append(row['evMotor'])
                engine = ' · '.join(engine_parts) or row.get('eng_dscr') or row['fuelType']
                qualifiers = ['US EPA model-year configuration']
                if row.get('eng_dscr'):
                    qualifiers.append(row['eng_dscr'])
                db.execute('INSERT INTO vehicle VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)', (
                    'epa:' + row['id'], row['make'], row['model'], int(row['year']), engine,
                    row['fuelType'], row['trany'], row['drive'], row['VClass'],
                    'https://www.fueleconomy.gov/ws/rest/vehicle/' + row['id'],
                    json.dumps(qualifiers, ensure_ascii=False), None, 'US'))
                count += 1
    return count


def phaeton_generations(year):
    if year < 2007: return 'GP0'
    if year == 2007: return 'GP0 / GP1'
    if year == 2008: return 'GP1 / GP2'
    if year < 2010: return 'GP2'
    if year == 2010: return 'GP2 / GP3'
    if year < 2013: return 'GP3'
    if year == 2013: return 'GP3 / GP4'
    return 'GP4'


def import_phaeton(db):
    # Production-year ranges and power figures transcribed from Volkswagen's archive.
    # A year boundary denotes potential variants within the year, never a build-date claim.
    variants = [
        ('3.2 V6', 2002, 2008, 177, 'Petrol', 'Front-wheel drive / 4MOTION'),
        ('3.6 V6 FSI', 2008, 2015, 206, 'Petrol', '4MOTION'),
        ('4.2 V8', 2003, 2016, 246, 'Petrol', '4MOTION'),
        ('6.0 W12', 2002, 2005, 309, 'Petrol', '4MOTION'),
        ('6.0 W12', 2005, 2016, 331, 'Petrol', '4MOTION'),
        ('3.0 V6 TDI', 2004, 2007, 165, 'Diesel', '4MOTION'),
        ('3.0 V6 TDI', 2007, 2008, 171, 'Diesel', '4MOTION'),
        ('3.0 V6 TDI', 2008, 2013, 176, 'Diesel', '4MOTION'),
        ('3.0 V6 TDI', 2013, 2015, 180, 'Diesel', '4MOTION'),
        ('5.0 V10 TDI', 2002, 2006, 230, 'Diesel', '4MOTION'),
    ]
    count = 0
    for number, (engine, first, last, kw, fuel, drive) in enumerate(variants):
        for year in range(first, last + 1):
            qualifiers = ['Typ 3D', f'{kw} kW', 'Volkswagen archive production year',
                          'Market and build-date dependent specification',
                          '2,881 mm standard / 3,001 mm long wheelbase; exact body requires selection']
            if '/' in phaeton_generations(year):
                qualifiers.append('Update introduced during this calendar year')
            if engine == '6.0 W12' and year > 2011:
                qualifiers.append('End-date discrepancy: VW profile lists 2016; VW 2022 retrospective reports 2011')
            db.execute('INSERT INTO vehicle VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)', (
                f'vw:phaeton:{number}:{year}', 'Volkswagen', 'Phaeton', year,
                f'{engine} · {kw} kW', fuel, 'Market / engine dependent', drive, 'Sedan / Saloon',
                VW_ENGINES, json.dumps(qualifiers, ensure_ascii=False), phaeton_generations(year),
                'Global archive; verify local-market equipment'))
            count += 1
    return count



ADEME_2015_URL = 'https://static.data.gouv.fr/resources/emissions-de-co2-et-de-polluants-des-vehicules-commercialises-en-france/20151015-121340/fic_etiq_edition_40-mars-2015.zip'
ADEME_CURRENT_URL = 'https://data.ademe.fr/data-fair/api/v1/datasets/ademe-car-labelling/raw'
ADEME_DATASET_URL = 'https://www.data.gouv.fr/datasets/emissions-de-co2-et-de-polluants-des-vehicules-commercialises-en-france'

_LEGACY_CONTINUATION = '[\u0080-\u00bf€‚ƒ„…†‡ˆ‰Š‹ŒŽ‘’“”•–—˜™š›œžŸ]'
_MOJIBAKE_SEQUENCE = re.compile(
    '[\u00c2-\u00df]' + _LEGACY_CONTINUATION
    + '|[\u00e0-\u00ef]' + _LEGACY_CONTINUATION + '{2}'
    + '|[\u00f0-\u00f4]' + _LEGACY_CONTINUATION + '{3}')


def normalize_ademe_text(value):
    """Recover complete legacy-decoded UTF-8 sequences inside mixed Unicode text."""
    original = value

    def repair(match):
        for encoding in ('cp1252', 'latin1'):
            try:
                return match[0].encode(encoding).decode('utf-8')
            except (UnicodeEncodeError, UnicodeDecodeError):
                continue
        return match[0]

    for _ in range(3):
        repaired = _MOJIBAKE_SEQUENCE.sub(repair, value)
        if repaired == value:
            break
        value = repaired
    if value != original or '\u00a0' in value or '\u202f' in value:
        return ' '.join(value.split())
    return value


def fold_name(value):
    return ''.join(char.lower() for char in unicodedata.normalize('NFKD', value) if char.isalnum())


def canonical_names(db):
    makes = {fold_name(row[0]): row[0] for row in db.execute('SELECT DISTINCT make FROM vehicle ORDER BY make')}
    makes.update({'skoda': 'Škoda', 'seat': 'SEAT', 'mercedes': 'Mercedes-Benz',
                  'mercedesbenz': 'Mercedes-Benz', 'mercedesamg': 'Mercedes-Benz',
                  'bmw': 'BMW', 'bmwi': 'BMW', 'mini': 'MINI', 'lamborghin': 'Lamborghini', 'rollsroyc': 'Rolls-Royce',
                  'mg': 'MG', 'ds': 'DS', 'cupra': 'Cupra', 'dacia': 'Dacia',
                  'peugeot': 'Peugeot', 'renault': 'Renault', 'citroen': makes.get('citroen', 'Citroën'), 'opel': 'Opel'})
    models = {(fold_name(row[0]), fold_name(row[1])): row[1] for row in db.execute('SELECT DISTINCT make,model FROM vehicle ORDER BY make,model')}
    return makes, models


def import_ademe(db, annual_archive, current_csv, current_metadata):
    makes, models = canonical_names(db)
    groups = {}
    input_provenance = []
    raw_count = 0

    def ingest(rows, edition, source_url, current):
        nonlocal raw_count
        for original in rows:
            row = {key: (value or '').strip() for key, value in original.items()}
            original_make = row.get('Marque' if current else 'lib_mrq_doss', '')
            original_model = row.get('Libellé modèle' if current else 'lib_mod_doss', '')
            description_key = 'Description Commerciale' if current else 'dscom'
            description = row.get(description_key, '')
            # Recover a trailing encoded NBSP before strip() can discard its
            # continuation character. The raw grouping key remains unchanged.
            display_description = normalize_ademe_text(original.get(description_key) or '').strip()
            if not original_make or not original_model or not description:
                continue
            raw_count += 1
            make = makes.get(fold_name(original_make), original_make.title())
            if fold_name(original_make) == 'jaguarlandroverlimited':
                matched_brands = [brand for brand in ['Jaguar', 'Land Rover'] if (fold_name(brand), fold_name(original_model)) in models]
                if len(matched_brands) == 1:
                    make = matched_brands[0]
            model = models.get((fold_name(make), fold_name(original_model)), original_model.title())
            if fold_name(original_make) == 'bmwi':
                commercial_model = re.match(r'^i([38])\b', description, re.IGNORECASE)
                if commercial_model:
                    model = 'i' + commercial_model[1]
            # Keep genuine source abbreviations; case normalization changes no model meaning.
            for acronym in ['Gti', 'Gtd', 'Tdi', 'Tsi', 'Sw', 'Suv', 'Rcz', 'Cr-V', 'Hr-V']:
                model = re.sub(r'\b' + re.escape(acronym) + r'\b', acronym.upper(), model)
            if make == 'Citroën':
                model = re.sub(r'^C(\d)', r'C\1', model, flags=re.IGNORECASE)
            fuel_code = row.get('Energie' if current else 'energ', '')
            fuel = ({'GO': 'Diesel', 'ES': 'Petrol', 'EL': 'Electricity', 'EH': 'Petrol hybrid',
                     'GH': 'Diesel hybrid', 'EE': 'Petrol / electric', 'GN': 'Natural gas',
                     'ES/GN': 'Petrol / natural gas', 'GN/ES': 'Natural gas / petrol',
                     'ES/GP': 'Petrol / LPG', 'GP/ES': 'LPG / petrol', 'FE': 'E85', 'GL': 'Diesel / electric',
                     'ESSENCE': 'Petrol', 'GAZOLE': 'Diesel', 'ELECTRIC': 'Electricity',
                     'ESS+ELEC HNR': 'Petrol hybrid', 'GAZ+ELEC HNR': 'Diesel hybrid',
                     'ELEC+ESSENC HR': 'Petrol plug-in hybrid', 'ELEC+GAZOLE HR': 'Diesel plug-in hybrid',
                     'SUPERETHANOL': 'E85', 'ESS+G.P.L.': 'Petrol / LPG'}.get(fuel_code, fuel_code))
            power = row.get('Puissance maximale' if current else 'puiss_max', '').replace(',', '.')
            engine_parts = [description]
            if current and row.get('Cylindrée', '').isdigit() and int(row['Cylindrée']) > 0:
                engine_parts.append(row['Cylindrée'] + ' cm³')
            if power:
                try:
                    engine_parts.append(f'{float(power):g} kW')
                except ValueError:
                    pass
            engine = ' · '.join(engine_parts)
            display_engine = ' · '.join([display_description] + engine_parts[1:])
            if current:
                gearbox_code = row.get('Type de boite', '')
                gearbox = {'AUTOMATIQUE': 'Automatic', 'MANUELLE': 'Manual'}.get(gearbox_code, gearbox_code)
                if row.get('Nombre rapports', '').isdigit() and int(row['Nombre rapports']) > 0:
                    gearbox += ' ' + row['Nombre rapports'] + '-spd'
                body = row.get('Carrosserie', '')
            else:
                gearbox_code = row.get('typ_boite_nb_rapp', '')
                pieces = gearbox_code.split()
                gearbox = {'A': 'Automatic', 'M': 'Manual', 'V': 'Continuously variable', 'D': 'Automated manual'}.get(pieces[0] if pieces else '', gearbox_code)
                if len(pieces) > 1 and pieces[1].isdigit() and int(pieces[1]) > 0:
                    gearbox += ' ' + pieces[1] + '-spd'
                body = 'Passenger car'
            identity = (edition, make, model, engine, fuel, gearbox, body)
            group = groups.setdefault(identity, {'rows': 0, 'cnits': set(), 'dates': set(),
                'original_make': original_make, 'original_model': original_model,
                'display_engine': display_engine,
                'fuel_code': fuel_code, 'gearbox_code': gearbox_code, 'source': source_url})
            group['rows'] += 1
            if row.get('cnit'):
                group['cnits'].add(row['cnit'])
            if row.get('date_maj'):
                group['dates'].add(row['date_maj'])

    if annual_archive:
        with zipfile.ZipFile(annual_archive) as source:
            names = [name for name in source.namelist() if name.endswith('.csv')]
            if names != ['fic_etiq_edition_40-mars-2015.csv']:
                raise ValueError('Expected the dated ADEME edition 40, March 2015 archive')
            text = source.read(names[0]).decode('cp1252')
        ingest(csv.DictReader(io.StringIO(text), delimiter=';'), '2015-03', ADEME_2015_URL, False)
        input_provenance.append({'edition': '2015-03', 'url': ADEME_2015_URL, 'sha256': hashlib.sha256(annual_archive.read_bytes()).hexdigest(),
                                 'dateMeaning': 'Edition 40, March 2015 French market listing; not vehicle model year or production year'})
    if current_csv or current_metadata:
        if not current_csv or not current_metadata:
            raise ValueError('Current ADEME CSV and its official dated metadata must be supplied together')
        metadata = json.loads(current_metadata.read_text())
        date = metadata.get('dataUpdatedAt', '')[:10]
        if not re.fullmatch(r'20\d\d-\d\d-\d\d', date) or metadata.get('id') != 'ademe-car-labelling':
            raise ValueError('Current ADEME snapshot requires a publisher-supplied update date')
        raw = gzip.decompress(current_csv.read_bytes()) if current_csv.suffix == '.gz' else current_csv.read_bytes()
        if hashlib.md5(raw).hexdigest() != metadata['originalFile']['md5']:
            raise ValueError('ADEME CSV does not match the publisher metadata checksum')
        rows = list(csv.DictReader(io.StringIO(raw.decode('utf-8-sig')), delimiter=';'))
        if len(rows) != metadata['count']:
            raise ValueError('ADEME CSV row count does not match publisher metadata')
        ingest(rows, date, ADEME_CURRENT_URL, True)
        input_provenance.append({'edition': date, 'url': ADEME_CURRENT_URL, 'sha256': hashlib.sha256(raw).hexdigest(),
                                 'metadataURL': 'https://data.ademe.fr/data-fair/api/v1/datasets/ademe-car-labelling',
                                 'metadataSHA256': hashlib.sha256(current_metadata.read_bytes()).hexdigest(),
                                 'publisherMetadataSHA256': metadata.get('publisherMetadataSHA256') or hashlib.sha256(current_metadata.read_bytes()).hexdigest(),
                                 'publisherUpdatedAt': metadata['dataUpdatedAt'], 'sourceRows': len(rows),
                                 'dateMeaning': 'Publisher dated French market snapshot; not vehicle model year or production year'})
    for identity, group in sorted(groups.items()):
        edition, make, model, engine, fuel, gearbox, body = identity
        key = hashlib.sha256(json.dumps(identity, ensure_ascii=False).encode()).hexdigest()
        qualifiers = [f'French market listing: {edition}; not model year or build date',
                      'ADEME / UTAC · Licence Ouverte / Open Licence',
                      f'Original make / model: {group["original_make"]} / {group["original_model"]}',
                      f'Source energy / transmission codes: {group["fuel_code"]} / {group["gearbox_code"]}']
        if group['rows'] > 1:
            qualifiers.append(f'{group["rows"]} source homologation rows share the displayed specifications')
        cnits = sorted(group['cnits'])
        if cnits:
            qualifiers.append('CNIT: ' + ', '.join(cnits[:8]) + (f' (+{len(cnits) - 8} source identifiers)' if len(cnits) > 8 else ''))
        if group['dates']:
            qualifiers.append('Source record updates: ' + ', '.join(sorted(group['dates'])))
        db.execute('INSERT INTO vehicle VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)', (
            # The display string is independent of the publisher-derived key,
            # keeping saved references stable across this encoding correction.
            f'ademe:{edition}:{key}', make, model, int(edition[:4]), group['display_engine'], fuel, gearbox,
            '', body, group['source'], json.dumps(qualifiers, ensure_ascii=False), None, 'France'))
    return {'records': len(groups), 'sourceRows': raw_count, 'inputs': input_provenance,
            'datasetURL': ADEME_DATASET_URL, 'licence': 'Licence Ouverte / Open Licence',
            'licenceURL': 'https://www.etalab.gouv.fr/licence-ouverte-open-licence',
            'attribution': 'Contains public vehicle specifications from ADEME / UTAC, French market editions 2015-03 and 2026-11-15. Case-normalized and grouped by identical displayed reference specifications.',
            'textNormalization': 'Complete UTF-8 sequences decoded as Windows-1252 or Latin-1 are recovered in engine descriptions. Affected whitespace is normalized. Publisher-derived record identifiers and input checksums are retained.',
            'yearMeaning': 'Market listing/reference edition only. These rows are excluded from VIN model-year candidate matching.'}

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--epa', type=Path, required=True)
    parser.add_argument('--vpic', type=Path, required=True)
    parser.add_argument('--output', type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument('--ademe-2015', type=Path, default=ROOT / 'data/vehicle-catalog/ademe-2015-03.zip')
    parser.add_argument('--ademe-current', type=Path, default=ROOT / 'data/vehicle-catalog/ademe-2026-11-15.csv.gz')
    parser.add_argument('--ademe-metadata', type=Path, default=ROOT / 'data/vehicle-catalog/ademe-2026-11-15.metadata.json')
    args = parser.parse_args()
    args.output.parent.mkdir(parents=True, exist_ok=True)
    temporary = args.output.with_suffix('.building.sqlite')
    if temporary.exists():
        temporary.unlink()
    db = sqlite3.connect(temporary)
    db.executescript('''
        PRAGMA journal_mode=OFF;
        PRAGMA synchronous=OFF;
        CREATE TABLE vehicle(id TEXT PRIMARY KEY, make TEXT NOT NULL, model TEXT NOT NULL, year INTEGER NOT NULL,
            engine TEXT, fuel TEXT, transmission TEXT, drive TEXT, body_style TEXT, source TEXT,
            qualifiers TEXT, generation TEXT, region TEXT);
        CREATE TABLE vin_make(id INTEGER PRIMARY KEY, name TEXT);
        CREATE TABLE vin_make_model(make_id INTEGER, model_id INTEGER);
        CREATE TABLE vin_manufacturer(id INTEGER PRIMARY KEY, name TEXT);
        CREATE TABLE vin_lookup(kind TEXT, id TEXT, name TEXT, PRIMARY KEY(kind,id));
        CREATE TABLE vin_wmi(id INTEGER PRIMARY KEY, wmi TEXT, manufacturer_id INTEGER, make_id INTEGER,
            vehicle_type INTEGER, country_id INTEGER, public_date TEXT, truck_type INTEGER);
        CREATE TABLE vin_wmi_make(wmi_id INTEGER, make_id INTEGER);
        CREATE TABLE vin_wmi_schema(wmi_id INTEGER, schema_id INTEGER, year_from INTEGER, year_to INTEGER);
        CREATE TABLE vin_schema(id INTEGER PRIMARY KEY, name TEXT, pending_qc INTEGER);
        CREATE TABLE vin_pattern(id INTEGER PRIMARY KEY, schema_id INTEGER, keys TEXT, element INTEGER,
            attribute TEXT, value TEXT, updated TEXT);
        CREATE TABLE metadata(key TEXT PRIMARY KEY, value TEXT);
    ''')
    epa_count = import_epa(db, args.epa)
    phaeton_count = import_phaeton(db)
    european = import_ademe(db, args.ademe_2015, args.ademe_current, args.ademe_metadata)
    vpic_counts = import_vpic(db, args.vpic)
    db.executescript('''
        CREATE INDEX vehicle_make_year ON vehicle(make,year);
        CREATE INDEX wmi_code ON vin_wmi(wmi);
        CREATE INDEX wmi_schema_year ON vin_wmi_schema(wmi_id,year_from,year_to);
        CREATE INDEX pattern_schema ON vin_pattern(schema_id);
        CREATE INDEX wmi_make_id ON vin_wmi_make(wmi_id);
        CREATE INDEX model_make_id ON vin_make_model(model_id);
        ANALYZE;
    ''')
    provenance = {
        'schemaVersion': 1,
        'retrieved': '2026-12-01',
        'epaURL': 'https://www.fueleconomy.gov/feg/epadata/vehicles.csv.zip',
        'epaSHA256': hashlib.sha256(args.epa.read_bytes()).hexdigest(),
        'epaRecords': epa_count,
        'epaCoverage': 'US EPA configurations, model years 1984–2027 in this snapshot',
        'vpicURL': 'https://vpic.nhtsa.dot.gov/downloads/vPICList_lite_2026_11.plain.zip',
        'vpicSHA256': hashlib.sha256(args.vpic.read_bytes()).hexdigest(),
        'vpicRawCounts': vpic_counts,
        'vpicIdentityPatterns': db.execute('SELECT count(*) FROM vin_pattern').fetchone()[0],
        'phaetonRecords': phaeton_count,
        'europeanMarketSupplement': european,
        'phaetonSources': [VW_PROFILE, VW_ENGINES, VW_HISTORY, VW_BODY],
        'phaetonCaveats': 'VW archive production-year intervals, not a local-market option matrix. Long-wheelbase availability is family-level. The official archive and retrospective disagree on W12 end date; retained explicitly. The archive mentions a 3.0-litre petrol version without a dated interval, so none was fabricated.',
        'vpicScope': 'All public WMI mappings and selected identity, powertrain, restraint, equipment and safety pattern facts. Excludes schemas awaiting QC, private attributes and formula patterns. Decoding resolves only unambiguous facts and preserves model-year alternatives. This derivative does not execute or copy stored procedures.',
        'rights': 'EPA and NHTSA US federal government data. Volkswagen supplement contains factual specifications and source URLs; editorial prose and brand artwork are excluded.'
    }
    db.executemany('INSERT INTO metadata VALUES (?,?)', [('provenance', json.dumps(provenance, ensure_ascii=False))])
    db.commit()
    db.execute('VACUUM')
    db.close()
    temporary.replace(args.output)
    args.output.with_suffix('.sources.json').write_text(json.dumps(provenance, indent=2, ensure_ascii=False) + '\n')
    print(json.dumps({key: value for key, value in provenance.items() if key.endswith('Records') or key.endswith('Patterns')}, indent=2))
    print(f'Database size {args.output.stat().st_size:,} bytes')


if __name__ == '__main__':
    main()

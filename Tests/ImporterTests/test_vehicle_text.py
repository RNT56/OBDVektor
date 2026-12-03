import csv
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location('vehicle_importer', ROOT / 'scripts/import-vehicle-data.py')
IMPORTER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(IMPORTER)


class VehicleTextTests(unittest.TestCase):
    def test_repairs_mixed_unicode_without_damaging_units(self):
        source = 'SystÃ¨me hybride rechargeable · 1580 cm³ · 77.2 kW'
        expected = 'Système hybride rechargeable · 1580 cm³ · 77.2 kW'
        self.assertEqual(IMPORTER.normalize_ademe_text(source), expected)
        self.assertEqual(IMPORTER.normalize_ademe_text('63kWhÂ\u00a0 ENGAGEÂ\u00a0'), '63kWh ENGAGE')
        self.assertEqual(IMPORTER.normalize_ademe_text('M4 Competition CoupÃ© · 2993 cm³'), 'M4 Competition Coupé · 2993 cm³')

    def test_preserves_real_accents_units_and_incomplete_sequences(self):
        source = 'Škoda · Citroën · Électrique · Côte · Âme · µg/km · 1580 cm³ · 77.2 kW · −10 °C'
        self.assertEqual(IMPORTER.normalize_ademe_text(source), source)
        self.assertEqual(IMPORTER.normalize_ademe_text('CoupÃ'), 'CoupÃ')
        self.assertEqual(IMPORTER.normalize_ademe_text('Already  spaced correctly'), 'Already  spaced correctly')

    def test_handles_repeated_encoding_and_is_idempotent(self):
        source = 'SystÃƒÂ¨me · 63kWhÂ\u00a0 ENGAGE · 77.2 kW'
        normalized = IMPORTER.normalize_ademe_text(source)
        self.assertEqual(normalized, 'Système · 63kWh ENGAGE · 77.2 kW')
        self.assertEqual(IMPORTER.normalize_ademe_text(normalized), normalized)
        self.assertEqual(IMPORTER.normalize_ademe_text('A â€“ B'), 'A – B')

    def test_import_repairs_display_engine_and_preserves_existing_source_identity(self):
        fields = ['Marque', 'Libellé modèle', 'Description Commerciale', 'Energie',
                  'Cylindrée', 'Puissance maximale', 'Type de boite', 'Nombre rapports', 'Carrosserie']
        row = ['NISSAN', 'ARIYA', '63kWhÂ\u00a0 ENGAGEÂ\u00a0', 'ELECTRIC',
               '0', '160', 'AUTOMATIQUE', '1', 'SUV']
        output = io.StringIO()
        writer = csv.writer(output, delimiter=';')
        writer.writerow(fields)
        writer.writerow(row)
        raw = output.getvalue().encode('utf-8')
        metadata = {'id': 'ademe-car-labelling', 'dataUpdatedAt': '2026-11-15T00:00:00Z',
                    'count': 1, 'originalFile': {'md5': hashlib.md5(raw).hexdigest()}}
        with tempfile.TemporaryDirectory() as folder, sqlite3.connect(':memory:') as database:
            source = Path(folder) / 'ademe.csv'
            source.write_bytes(raw)
            provenance = Path(folder) / 'ademe.metadata.json'
            provenance.write_text(json.dumps(metadata))
            database.execute('CREATE TABLE vehicle (id TEXT, make TEXT, model TEXT, year INTEGER, '
                             'engine TEXT, fuel TEXT, transmission TEXT, drive TEXT, body_style TEXT, '
                             'source TEXT, qualifiers TEXT, generation TEXT, region TEXT)')
            IMPORTER.import_ademe(database, None, source, provenance)
            identifier, engine = database.execute('SELECT id,engine FROM vehicle').fetchone()
        legacy_identity = ('2026-11-15', 'Nissan', 'Ariya', row[2].strip() + ' · 160 kW',
                           'Electricity', 'Automatic 1-spd', 'SUV')
        expected_hash = hashlib.sha256(json.dumps(legacy_identity, ensure_ascii=False).encode()).hexdigest()
        self.assertEqual(identifier, 'ademe:2026-11-15:' + expected_hash)
        self.assertEqual(engine, '63kWh ENGAGE · 160 kW')


if __name__ == '__main__':
    unittest.main()

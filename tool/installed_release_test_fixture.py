"""Synthetic SQLite input for frozen Beta and RC build 8 projection tests."""
import json
from pathlib import Path


def create_schema_one(db):
    # These tests must work in shallow CI checkouts without historical Git objects.
    snapshot = (Path(__file__).resolve().parents[1]
                / 'packages/meshchan_core/drift_schemas/drift_schema_v1.json')
    types = {'string': 'TEXT', 'int': 'INTEGER'}
    for entity in json.loads(snapshot.read_text())['entities']:
        data = entity['data']
        if entity['type'] == 'index':
            db.execute(data['sql'])
        elif entity['type'] == 'table':
            columns = [f"{c['name']} {types[c['moor_type']]} {c['customConstraints']}"
                       for c in data['columns']]
            db.execute(f"CREATE TABLE {data['name']} ({', '.join(columns)})")
        else:
            raise ValueError('Unexpected schema 1 entity')
    db.execute('PRAGMA user_version=1')

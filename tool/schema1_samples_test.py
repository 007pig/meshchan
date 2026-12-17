"""Negative controls for the historical sample gate."""
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

import schema1_samples as samples


class SampleTest(unittest.TestCase):
    def setUp(self):
        # Minimal in-memory validator inputs, never used as SQLite fixtures.
        self.data = {
            'columns': {
                'stored_drafts': ['body'],
                'stored_settings': ['default_profile_id', 'diagnostic_history_limit'],
                'stored_profiles': ['id', 'name', 'port_hint', 'operation'],
                'stored_runs': ['run_id', 'app_version', 'record_state', 'logical_ended_at_us',
                                'result_json', 'recovered_at_us', 'recovery_reason',
                                'profile_id', 'operation', 'prepared_at_us'],
            },
            'rows': {
                'stored_drafts': [[samples.BODY]],
                'stored_settings': [['default', 1000]],
                'stored_profiles': [['default', 'legacy send', None, 'send'],
                                    ['hinted', 'fixture send', '/synthetic/dev2', 'send']],
                'stored_runs': [['run', '0.1.0-dev.2', 'settled', 2, '{}', None, None,
                                 'default', 'send', 1]],
            },
        }
        samples.validate(self.data, 'dev2', ['run'])

    def test_wrong_version_even_on_second_run(self):
        runs = self.data['rows']['stored_runs']
        runs.append(['second', '0.1.0-rc.1', *runs[0][2:]])
        with self.assertRaisesRegex(ValueError, 'producer'):
            samples.validate(self.data, 'dev2', ['run', 'second'])

    def test_empty_table(self):
        self.data['rows']['stored_runs'].clear()
        with self.assertRaisesRegex(ValueError, 'Empty'):
            samples.validate(self.data, 'dev2', [])

    def test_missing_hint(self):
        self.data['rows']['stored_profiles'][1][2] = None
        with self.assertRaisesRegex(ValueError, 'port hint'):
            samples.validate(self.data, 'dev2', ['run'])

    def test_nested_leaks(self):
        profiles = self.data['rows']['stored_profiles']
        for value in [{'profileId': None}, 'legacy send', '/synthetic/dev2',
                      'synthetic-1b8', 'A7', '0011133c3e80ff', '001180ff',
                      '505249564154455f43484154', 'frame: 00 11 80 FF']:
            with self.subTest(value=value), self.assertRaises(ValueError):
                samples.safe({'items': [value]}, profiles)

    def test_export_time_is_checked_and_false_is_distinct_from_zero(self):
        data = dict(diagnosticSummaryFormatVersion=1, runs=[False],
                    exportedAt='2026-12-12T00:00:00.123456Z')
        original = samples.canonical(samples.comparable(data))
        data.update(exportedAt='2026-12-12T00:00:01.123456Z')
        self.assertEqual(original, samples.canonical(samples.comparable(data)))
        for value in [0, None]:
            data.update(runs=[value])
            self.assertNotEqual(original, samples.canonical(samples.comparable(data)))
        data.update(exportedAt='2026-12-12')
        with self.assertRaises(ValueError):
            samples.comparable(data)

    def test_copy_refuses_changed_sidecar_and_existing_destination(self):
        with TemporaryDirectory() as temp:
            root = Path(temp)
            source = root / 'source'
            source.mkdir()
            (source / 'meshchan.sqlite').write_bytes(b'main')
            files = samples.database_files(source)
            target = root / 'copy'
            samples.copy_closed(source, target, files)
            with self.assertRaises(FileExistsError):
                samples.copy_closed(source, target, files)
            (source / 'meshchan.sqlite-wal').write_bytes(b'changed')
            with self.assertRaisesRegex(ValueError, 'digest'):
                samples.copy_closed(source, root / 'other', files)

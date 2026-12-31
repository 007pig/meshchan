import unittest

import check_phase2e_counts as counts


class MatrixTest(unittest.TestCase):
    def setUp(self):
        self.lines = [
            f'Shell: QUIT completed {hold} resume={flag}'
            for hold in counts.HOLDS.split() for flag in ('true', 'false')
        ]
        for name, trial in counts.scenarios():
            size = counts.BYTES[trial]
            self.lines.append(f'Shell: TCP {name} calls={size} bytes={size}')
            if trial in counts.RECORDED:
                reads = 2 if trial in ('read', 'twice') else 1
                ok = {'read': 1, 'accepted': 1, 'twice': 2}.get(trial, 0)
                self.lines.append(f'RUN {name} q={reads} ok={ok} intermediate=2 final=1')
        self.lines.append('All tests passed!')

    def test_split_writes_and_order_do_not_change_case_identity(self):
        other = [line.replace('calls=24 ', 'calls=25 ') for line in reversed(self.lines)]
        result = counts.compare(self.lines, other)
        self.assertEqual(len(result), 20)
        self.assertEqual(result['check B=none'], dict(focusedCalls=24, fullCalls=25, bytes=24))
        self.assertEqual(sum('reads' in row for row in result.values()), 14)

    def test_equal_line_counts_cannot_hide_missing_data(self):
        for old, new in [('queued OK', 'late OK'), ('bytes=74', 'bytes=73'),
                         ('intermediate=2', 'intermediate=1'), ('final=1', 'final=0'),
                         ('backoff', 'observer'), ('All tests passed!', 'Failed')]:
            with self.subTest(old=old), self.assertRaises(ValueError):
                counts.parse(line.replace(old, new) for line in self.lines)

    def test_skipped_quit_cannot_hide_behind_a_successful_suite(self):
        full = self.lines[:-1] + [
            '00:20 +20: interop_test.dart: Closed interop stores render saved choices and attributed History',
            '00:21 +20 ~1: All tests passed!',
        ]
        counts.compare(self.lines, full)
        skipped = [
            '00:01 +0: quit_matrix_test.dart: Native and Flutter Quit at backoff, Continue first: true',
            *full[1:-1],
            '00:21 +19 ~2: All tests passed!',
        ]
        for pair in [(skipped, full), (self.lines, skipped), (skipped, skipped)]:
            with self.assertRaisesRegex(ValueError, 'Incomplete or repeated Quit case'):
                counts.compare(*pair)

    def test_missing_case_is_rejected(self):
        for index in (0, 20, -2):
            lines = self.lines.copy()
            del lines[index]
            with self.subTest(index=index), self.assertRaises(ValueError):
                counts.parse(lines)

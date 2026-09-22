import json
from pathlib import Path
import tempfile
import unittest

from run_pmu_boundary_tests import aggregate_results, manifest_digest, validate_output


class BoundaryRunnerTest(unittest.TestCase):
    def test_preserves_failed_throughput_and_other_cases_without_mixing_sources(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            def save(source, case, status):
                directory = root/'runs'/source/case
                directory.mkdir(parents=True)
                (directory/'result.json').write_text(json.dumps({
                    'case': case, 'status': status, 'source_digest': source,
                    'provenance_status': 'pre_run_full_bsv_manifest'}))
            save('first', 'read_ii1', 'failed')
            save('first', 'retirement', 'passed')
            aggregate_results(root)
            save('second', 'read_ii1', 'passed')
            groups = {g['source_digest']: g for g in aggregate_results(root)['source_groups']}
            self.assertEqual({r['case']: r['status'] for r in groups['first']['cases']},
                             {'read_ii1': 'failed', 'retirement': 'passed'})
            self.assertEqual([r['case'] for r in groups['second']['cases']], ['read_ii1'])

    def test_source_change_changes_identity(self):
        a = {'source_digests': {'wrapper': 'old', 'core': 'unchanged'}}
        b = {'source_digests': {'wrapper': 'new', 'core': 'unchanged'}}
        self.assertNotEqual(manifest_digest(a), manifest_digest(b))
        self.assertEqual(manifest_digest(a), manifest_digest(json.loads(json.dumps(a))))

    def test_exit_zero_failure_text_and_wrong_marker_are_rejected(self):
        validate_output('PASSED: expected', 'PASSED: expected')
        for text in ['FAILED: bad\nPASSED: expected', 'FATAL', '', 'PASSED: another']:
            with self.assertRaises(RuntimeError):
                validate_output(text, 'PASSED: expected')


if __name__ == '__main__':
    unittest.main()

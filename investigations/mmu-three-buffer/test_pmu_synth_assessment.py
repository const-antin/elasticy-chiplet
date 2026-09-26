from contextlib import redirect_stdout
import io
import os
from pathlib import Path
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import pmu_synth_assessment as adapter


class AssessmentAdapterTest(unittest.TestCase):
    def test_build_jobs_overrides_upstream_eight(self):
        calls = []

        class StopBeforeBuild(Exception):
            pass

        def model(repo, grid_n, opt_level, scalar_bits, **kwargs):
            calls.append((repo, opt_level, os.environ['DAM_BUILD_JOBS'], kwargs))
            raise StopBeforeBuild

        fake = SimpleNamespace(
            bench=SimpleNamespace(MODES={'baseline': dict(sizes=[2,16,64], limits=[2,20])}),
            backend=SimpleNamespace(ensure_model=model), snapshot=lambda p: None)

        def upstream_main():
            os.environ['DAM_BUILD_JOBS'] = '8'
            fake.backend.ensure_model(Path('/live'), 1, 2, 4)

        fake.main = upstream_main
        with patch.object(adapter, 'load_sweep', return_value=fake), patch.dict(os.environ), \
             patch('sys.argv', ['adapter', '--work', '/tmp/snapshot', '--output', '/tmp/results', '--execute']), \
             redirect_stdout(io.StringIO()), self.assertRaises(StopBeforeBuild):
            adapter.main()
        self.assertEqual(calls, [(Path('/tmp/snapshot').resolve(), 0, '2', dict(grid_x=4, grid_y=4))])


if __name__ == '__main__':
    unittest.main()

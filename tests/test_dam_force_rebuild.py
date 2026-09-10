"""Verify the force override reaches both compilation stages without invoking BSC."""
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
import run_flow
import dam_backend


class ForceRebuildTest(unittest.TestCase):
    def test_forcing_uses_fresh_encoder_directories_and_rebuilds_model(self):
        with TemporaryDirectory() as directory:
            out = Path(directory)
            config = out / 'hwsim/graph/PackedConfigs.bsv'
            config.parent.mkdir(parents=True)
            config.write_text('// fake config: compilation is mocked\n')
            builds = []
            with patch.object(run_flow, 'run', side_effect=lambda cmd, **kw: builds.append(cmd) or 0), \
                 patch.object(dam_backend, 'run', return_value=(True, None)) as simulate:
                for force in (False, False, True, True):
                    self.assertTrue(run_flow.stage_elasticy(
                        out, chiplets=run_flow.ChipletConfig(), backend='dam',
                        dam_force_rebuild=force)[0])
                    self.assertEqual(simulate.call_args.kwargs['force_rebuild'], force)
            dirs = [next(x for x in cmd if x.startswith('B_SIM_BUILD_DIR=')) for cmd in builds]
            self.assertEqual(dirs[0], dirs[1])
            self.assertEqual(len(set(dirs)), 3)
            self.assertIn('-forced-', dirs[2])
            self.assertIn('-forced-', dirs[3])


if __name__ == '__main__':
    unittest.main()

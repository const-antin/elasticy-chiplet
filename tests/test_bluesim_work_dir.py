"""Keep builds in elasticy and simulation beside instructions and data."""
import sys
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
import run_flow


class BluesimWorkDirTest(unittest.TestCase):
    def test_real_sidecars_and_current_instructions_are_preserved(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            elasticy = root / 'elasticy'
            elasticy.mkdir()
            (elasticy / 'instructions.hex').write_text('1234\n')
            out = root / 'out'
            step = out / 'step'
            step.mkdir(parents=True)
            (step / '7.hex').write_text('00000003\n00000004\n')
            (step / 'instructions.hex').write_text('outdated\n')
            with patch.object(run_flow, 'REPO_ROOT', root):
                run_dir = run_flow.prepare_bluesim_data(out)
            self.assertEqual((run_dir / '7.hex').read_bytes(), (step / '7.hex').read_bytes())
            self.assertEqual((run_dir / 'instructions.hex').read_text(), '1234\n')
            self.assertEqual((step / 'instructions.hex').read_text(), 'outdated\n')

    def test_simulation_uses_program_data_directory(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            elasticy = root / 'elasticy'
            elasticy.mkdir()
            (elasticy / 'instructions.hex').write_text('1234\n')
            out = root / 'out'
            packed = out / 'hwsim/graph/PackedConfigs.bsv'
            packed.parent.mkdir(parents=True)
            packed.write_text('// mock config\n')
            with patch.object(run_flow, 'REPO_ROOT', root), \
                 patch.object(run_flow, 'native_make', return_value=['make']), \
                 patch.object(run_flow, 'prepare_bluesim_data', return_value=out / 'step'), \
                 patch.object(run_flow, 'run', return_value=0) as run:
                self.assertTrue(run_flow.stage_elasticy(out)[0])
            phase_b = run.call_args
            self.assertEqual(phase_b.kwargs['cwd'], elasticy)
            self.assertIn(f'SIM_WORK_DIR={out / "step"}', phase_b.args[0])
            self.assertFalse(any(arg.startswith('SIM_ARGS=') for arg in phase_b.args[0]))


if __name__ == '__main__':
    unittest.main()

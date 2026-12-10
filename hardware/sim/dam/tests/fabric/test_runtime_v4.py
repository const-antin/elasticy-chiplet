"""Production DAM runtime scheduling with independent strict v4 processes."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
DAM = HERE.parents[1]


class RuntimeV4Test(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.target = Path(os.environ.get('CARGO_TARGET_DIR', '/tmp/hybrid-dam-runtime-target'))
        subprocess.run(['cargo', 'build', '--offline', '--locked', '--manifest-path', str(DAM/'runtime/Cargo.toml')],
                       env=dict(os.environ, CARGO_TARGET_DIR=str(cls.target)), check=True, capture_output=True, timeout=120)

    def run_case(self, credits=1, mismatch=False, archived_v4=False):
        with tempfile.TemporaryDirectory(prefix='dam-v4-fabric-') as directory:
            out = Path(directory)
            shutil.copy2(HERE/'fake_node_v4.py', out/'node')
            (out/'node').chmod(0o755)
            model = dict(grid_n=2, width=5, height=6, lanes=110, data_words=43,
                         config_words=256, protocol_version=4 if archived_v4 else 5, transport_mode=1,
                         data_bits=1364, control_bits=472, data_vcs=4, data_depth=2,
                         control_depth=2, skid_slots=4, grid_x=2, grid_y=2 if mismatch else 1)
            (out/'model.json').write_text(json.dumps(model))
            (out/'instructions.hex').write_text('00000000\n')
            config = dict(grid_n=2, grid_x=2, grid_y=1, model=str(out/'node'),
                          instructions=str(out/'instructions.hex'), data_dir=str(out), run_dir=str(out/'run'),
                          max_cycles=128, epoch_cycles=16, quiet_cycles=8, credits=credits, period=1)
            (out/'config.json').write_text(json.dumps(config))
            result = subprocess.run([self.target/'debug/elasticy-dam', 'fabric', out/'config.json'],
                                    text=True, capture_output=True, timeout=25)
            if archived_v4:
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('pre-merge typed-v4 model is ambiguous', result.stderr)
                self.assertFalse((out/'run/chip_0.log').exists())
                return
            if mismatch:
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('topology', result.stderr)
                return
            if credits:
                self.assertEqual(result.returncode, 0, result.stderr)
                report = json.loads((out/'run/report.json').read_text())
                self.assertEqual(report['channel_depth'], 1)
                self.assertEqual(report['host_ticks_per_cycle'], 2)
                self.assertEqual(report['boundary_transfers'], 160)
            else:
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('did not complete within 128 cycles', result.stderr)
                self.assertFalse((out/'run/report.json').exists())
            log = (out/'run/chip_1.log').read_text()
            for plane in range(5):
                records = [(int(n), int(c)) for n, c in re.findall(rf'RX plane={plane} sequence=(\d+) cycle=(\d+)', log)]
                if plane == 0 and not credits:
                    self.assertEqual(records, [])
                else:
                    self.assertEqual([n for n, _ in records], list(range(32)))
                    self.assertEqual(records[-1][1]-records[0][1], 31)

    def test_five_planes_depth_one_sustain_one_per_hardware_cycle(self):
        self.run_case()

    def test_data_budget_does_not_block_control_or_hide_pending_data(self):
        self.run_case(credits=0)

    def test_compiled_pending_bound_topology_must_match(self):
        self.run_case(mismatch=True)

    def test_archived_typed_v4_is_rejected_before_worker_launch(self):
        self.run_case(archived_v4=True)


if __name__ == '__main__':
    unittest.main()

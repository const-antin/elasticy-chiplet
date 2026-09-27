"""Pin transport and scalar settings used by the model hardware runner."""
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
from types import SimpleNamespace
ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT/'scripts'))
import dam_backend

class HybridRunConfig(unittest.TestCase):
    def test_requested_transport_is_recorded_with_scalar1(self):
        with tempfile.TemporaryDirectory() as temp:
            base=Path(temp);(base/'elasticy').mkdir();(base/'elasticy/instructions.hex').write_text('0\n');out=base/'flow';(out/'hwsim').mkdir(parents=True)
            def capture(path, **kwargs):
                cfg=json.loads(path.read_text())
                self.assertEqual(cfg['transport_mode'], 'hybrid')
                self.assertEqual(cfg['scalar_bits'], 1)
                self.assertEqual(cfg['opt_level'], 0)
                self.assertFalse(cfg['chiplet'])
                return True, None
            chip=SimpleNamespace(grid_x=4,grid_y=4,grid_n=1,separate=False,credits=1,period=1,bypass=True,design='monolithic-n4-4x4',bandwidth_hex=lambda:'1\n')
            with patch.dict('os.environ', {'DAM_TRANSPORT_MODE':'hybrid'}), patch.object(dam_backend,'load_backend',return_value=SimpleNamespace(run_config=capture)):
                self.assertTrue(dam_backend.run(out,chip,repo_root=base,opt_level=0)[0])
if __name__=='__main__':unittest.main()

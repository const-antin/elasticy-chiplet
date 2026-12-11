"""Regressions for the hardware-addressed input image format."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import numpy as np

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
from run import prepare_data

class InputImages(unittest.TestCase):
    def test_mock_tensor_io_requires_and_preserves_metadata(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            graph={'files':[dict(id=0,write=False,metadata=False),
                            dict(id=1,write=False,metadata=True)]}
            with self.assertRaisesRegex(ValueError,'real input'):
                prepare_data(graph,root,root/'missing',4,True)
            (root/'1.hex').write_text('12345678\n000000a5\n')
            prepare_data(graph,root,root/'data',4,True)
            self.assertFalse((root/'data/0.hex').exists())
            self.assertEqual((root/'data/1.hex').read_bytes(),(root/'1.hex').read_bytes())
            self.assertEqual(json.loads((root/'data/input-conversion.json').read_text())['mocked_tensor_files'],[0])
    def test_attention_mask_infinities_are_recorded_as_signed_extrema(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            np.save(root/'LinearOffChipLoad_0.npy',np.array([[-np.inf,np.inf,2.75,-2.75]]))
            graph={'files':[dict(id=0,write=False,tile_shape=[1,4],tensor_grid=[1,1,1,1])]}
            prepare_data(graph,root,root/'data',4)
            self.assertEqual(int((root/'data/0.hex').read_text(),16),0xe278)
            report=json.loads((root/'data/input-conversion.json').read_text())
            self.assertEqual(report['converted_files'],[dict(file_id=0,positive_infinity=1,negative_infinity=1)])

    def test_nan_input_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            np.save(root/'LinearOffChipLoad_0.npy',np.array([[np.nan]]))
            graph={'files':[dict(id=0,write=False,tile_shape=[1,1],tensor_grid=[1,1,1,1])]}
            with self.assertRaisesRegex(ValueError,'NaN'):
                prepare_data(graph,root,root/'data',4)

    def image(self, shape, physical, grid):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp); data=np.arange(np.prod(shape)).reshape(shape)%8
            np.save(root/'LinearOffChipLoad_0.npy',data)
            graph={'files':[dict(id=0,write=False,tile_shape=physical,tensor_grid=grid,metadata=False)]}
            prepare_data(graph,root,root/'data',4)
            packed=[int(line,16) for line in (root/'data/0.hex').read_text().splitlines()]
            tiles=[np.array([(word>>(4*i))&15 for i in range(np.prod(physical))]).reshape(physical) for word in packed]
            return data,tiles

    def test_small_logical_tiles_are_individually_padded(self):
        data,tiles=self.image((4,4),(4,4),[2,2,1,1])
        self.assertEqual(len(tiles),4)
        for i,tile in enumerate(tiles):
            r,c=divmod(i,2)
            np.testing.assert_array_equal(tile[:2,:2],data[r*2:r*2+2,c*2:c*2+2])
            self.assertFalse(tile[2:,:].any());self.assertFalse(tile[:,2:].any())

    def test_large_logical_tile_physical_tiles_stay_contiguous(self):
        data,tiles=self.image((4,8),(2,2),[1,2,2,2])
        self.assertEqual(len(tiles),8)
        for logical in range(2):
            for sub in range(4):
                r,c=divmod(sub,2)
                np.testing.assert_array_equal(tiles[logical*4+sub],data[r*2:r*2+2,logical*4+c*2:logical*4+c*2+2])

    def test_input_output_alias_rejected_in_either_order(self):
        with tempfile.TemporaryDirectory() as tmp:
            p=Path(tmp)
            for i,files in enumerate(([dict(id=0,write=True),dict(id=0,write=False)], [dict(id=0,write=False),dict(id=0,write=True)])):
                with self.assertRaisesRegex(ValueError,'both input and output'):
                    prepare_data({'files':files},p,p/str(i),4)

    def test_unsupported_operator_rejected_before_build(self):
        with tempfile.TemporaryDirectory() as tmp:
            p=Path(tmp)/'graph.json';p.write_text(json.dumps(dict(schema_version=1,nodes=[dict(id=7,kind='NoSuchHardware')],links=[])))
            result=subprocess.run([sys.executable,str(ROOT/'run.py'),str(p),'--data-dir',tmp],capture_output=True,text=True)
            self.assertNotEqual(result.returncode,0)
            self.assertIn('Unsupported node 7',result.stderr)
            self.assertNotIn('Building independent',result.stdout)

if __name__=='__main__':unittest.main()

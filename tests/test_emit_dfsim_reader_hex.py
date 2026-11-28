"""Control sidecars must match unified metadata and selector reader widths."""

import importlib.util
from pathlib import Path
import tempfile
import unittest

import numpy as np


spec = importlib.util.spec_from_file_location(
    "emit_dfsim_reader_hex",
    Path(__file__).resolve().parents[1] / "scripts" / "emit_dfsim_reader_hex.py",
)
emitter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(emitter)


class ReaderHexTests(unittest.TestCase):
    def test_metadata_uses_32_bit_transport_with_u32_values(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory)
            values = np.array([0, 1, 31, 0xFFFFFFFF, 0x100000002], dtype=np.uint64)
            np.save(out / "MetadataGen_90.npy", values)
            for random_readers in (False, True):
                with self.subTest(random_readers=random_readers):
                    path = emitter._emit_spec(
                        out,
                        {"file_path_id": 90, "total_tiles": len(values),
                         "reader_kind": "metadata_gen"},
                        random_readers=random_readers, random_seed=42,
                    )
                    lines = path.read_text().splitlines()
                    self.assertEqual([len(line) for line in lines], [8] * len(values))
                    self.assertEqual([int(line, 16) for line in lines],
                                     [0, 1, 31, 0xFFFFFFFF, 2])
                    self.assertTrue(path.read_bytes().endswith(b"\n"))

    def test_legacy_metadata_transport_is_explicit(self):
        self.assertEqual(emitter._metadata_hex_line(0x80000001, bits=128),
                         "00000000000000000000000080000001")

    def test_selector_transport_stays_128_bits(self):
        self.assertEqual(len(emitter._multihot_row_to_hex(np.array([1, 0]))), 32)

    def test_selector_bit_index_matches_expert_index(self):
        self.assertEqual(int(emitter._multihot_row_to_hex(np.array([1, 0, 0, 0])), 16), 1)
        self.assertEqual(int(emitter._multihot_row_to_hex(np.array([0, 1, 0, 1])), 16), 10)

    def test_float_data_keeps_32_bit_transport(self):
        self.assertEqual(emitter._f32_hex_line(1.0), "3f800000")


class NumericReaderHexTests(unittest.TestCase):
    @staticmethod
    def decode(text):
        bits=np.array([(int(text,16)>>(16*i))&65535 for i in range(256)],dtype=np.uint32)
        return (bits<<16).view(np.float32).reshape(16,16)

    def test_full_tile_roundtrip_all_256_lanes(self):
        source=np.arange(256,dtype=np.float32).reshape(16,16)
        text=emitter._full_tile_hex(source)
        self.assertEqual(len(text),1024)
        np.testing.assert_array_equal(self.decode(text),source)

    def test_logical_blocks_and_transpose_preserve_every_coordinate(self):
        source=np.arange(2*32*16,dtype=np.float32).reshape(2,32,16)/8
        bank=emitter._numeric_tile_bank(source,32,16)
        transposed=emitter._numeric_tile_bank(source,32,16,True)
        self.assertEqual(len(bank),4)
        for i in range(4):
            expected=source.reshape(4,16,16)[i]
            rounded=(emitter._bf16_bits(expected).astype(np.uint32)<<16).view(np.float32)
            np.testing.assert_array_equal(self.decode(bank[i]),rounded)
            np.testing.assert_array_equal(self.decode(transposed[i]),rounded.T)

    def test_partial_tile_padding_is_zero(self):
        result=self.decode(emitter._full_tile_hex(np.ones((2,8),dtype=np.float32)))
        expected=np.zeros((16,16),dtype=np.float32);expected[:2,:8]=1
        np.testing.assert_array_equal(result,expected)

    def test_rounding_ties_and_nan(self):
        raw=np.array([0x3f808000,0x3f818000,0x7f800001,0xff800001],dtype=np.uint32)
        got=emitter._bf16_bits(raw.view(np.float32))
        self.assertEqual(got[:2].tolist(),[0x3f80,0x3f82])
        self.assertTrue(all((int(x)&0x7fc0)==0x7fc0 for x in got[2:]))


    def test_numeric_plan_walks_transposed_physical_addresses(self):
        emitter._ensure_step_tl_paths()
        from proto import graph_pb2
        import json
        with tempfile.TemporaryDirectory() as directory:
            out=Path(directory);source=np.arange(2*32*48,dtype=np.float32).reshape(2,32,48)/16
            np.save(out/'source.npy',source)
            graph=graph_pb2.ProgramGraph();op=graph.operators.add();op.id=7
            load=op.linear_off_chip_load;load.tile_row=32;load.tile_col=48;load.npy_path='source.npy'
            pb=out/'graph.pb';pb.write_bytes(graph.SerializeToString())
            plan=out/'plan.json';plan.write_text(json.dumps([dict(file_path_id=7,total_tiles=12,reader_kind='address_reader',out_shape_tiled=[2,3,2],stride_tiled=[6,1,3],transposed_read=True)]))
            paths=emitter.emit_numeric_from_plan(out,plan,pb)
            got=paths[0].read_text().splitlines();bank=emitter._numeric_tile_bank(source,32,48,True)
            self.assertEqual(got,[bank[i] for i in [0,3,1,4,2,5,6,9,7,10,8,11]])
            # Highest coordinate survives full-width emission and physical transpose.
            np.testing.assert_array_equal(self.decode(got[-1]),self.decode(bank[-1]))
            original=json.loads(plan.read_text())[0]
            plan.write_text(json.dumps([original,dict(original,par_offset=1)]))
            with self.assertRaisesRegex(ValueError,'distinct parallel address walks'):
                emitter.emit_numeric_from_plan(out,plan,pb)


if __name__ == "__main__":
    unittest.main()

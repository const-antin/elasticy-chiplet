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


if __name__ == "__main__":
    unittest.main()

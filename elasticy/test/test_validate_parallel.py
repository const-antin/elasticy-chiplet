"""Parallel configuration limits must match layout storage, not token slots."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "res"))
from validate_program import check_parallel_configs


class ParallelBoundsTest(unittest.TestCase):
    def errors(self, n, m, rows=2, mode="Blocked_To_Linear", accum=5):
        return check_parallel_configs([dict(line=1, name="fixture", bufferize_configs=[dict(
            parallel_n=n, parallel_m=m, parallel_rows_per_mgroup=rows,
            parallel_mode=mode, storage_limit=4096, accum_rank=accum)])])

    def test_multiple_accumulation_groups(self):
        self.assertEqual(self.errors(2, 3), [])
        self.assertEqual(self.errors(1, 4, accum=3), [])

    def test_full_layout_table(self):
        self.assertEqual(self.errors(32, 4), [])
        self.assertEqual(self.errors(2, 4, rows=32, mode="Linear_To_Blocked", accum=None), [])

    def test_one_group_128_heads(self):
        self.assertEqual(self.errors(128, 1), [])
        self.assertEqual(self.errors(2, 1, rows=128, mode="Linear_To_Blocked", accum=None), [])

    def test_matrix_head_overflow(self):
        self.assertTrue(any("128-entry" in e for e in self.errors(32, 5)))
        self.assertTrue(any("128-entry" in e for e in self.errors(2, 5, rows=32, mode="Linear_To_Blocked", accum=None)))

    def test_group_head_overflow(self):
        self.assertTrue(self.errors(129, 1))
        self.assertTrue(self.errors(2, 1, rows=129, mode="Linear_To_Blocked", accum=None))


if __name__ == "__main__":
    unittest.main()

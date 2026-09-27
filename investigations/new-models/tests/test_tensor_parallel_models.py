"""Numerical checks for explicit projection lanes, including streamed heads."""
import sys
from pathlib import Path
import tempfile
import unittest
ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT/'investigations/mamba-dit-semantics'), str(ROOT/'investigations/dflash-layer')]
from config import Config
from validate import run as dflash_run
from mamba_layer import run as mamba_run

class TensorParallelModels(unittest.TestCase):
    def test_dflash_intermediate_channel_mlp_partition(self):
        c = Config(schedule='rolled-staged', dtype='float32', hidden_size=256,
                   query_heads=4, kv_heads=2, head_dim=16,
                   intermediate_size=256, isl=16, block_length=16,
                   tensor_parallel=4, attention_parallel=2,
                   mlp_partition='intermediate')
        with tempfile.TemporaryDirectory() as out:
            r = dflash_run(c, out, seed=7)
        self.assertTrue(r['passed'])
        self.assertTrue(r['checks']['b0.mlp']['passed'])
        self.assertTrue(r['checks']['b0.output']['passed'])

    def test_dflash_parallel_attention_heads(self):
        c = Config(schedule='rolled-staged', dtype='float32', hidden_size=256,
                   query_heads=4, kv_heads=2, head_dim=16,
                   intermediate_size=256, isl=16, block_length=16,
                   tensor_parallel=2, attention_parallel=2)
        with tempfile.TemporaryDirectory() as out:
            r = dflash_run(c, out)
        self.assertTrue(r['passed'])
        self.assertTrue(r['checks']['b0.probabilities0']['passed'])
        self.assertTrue(r['checks']['b0.output']['passed'])

    def test_streamed_dflash_heads_with_parallel_projections(self):
        c = Config(schedule='rolled', dtype='float32', hidden_size=256,
                   query_heads=4, kv_heads=2, head_dim=16,
                   intermediate_size=256, isl=16, block_length=16,
                   tensor_parallel=2)
        with tempfile.TemporaryDirectory() as out:
            r = dflash_run(c, out)
        self.assertTrue(r['passed'])
        self.assertTrue(any(g['degree'] == 2 for g in r['tensor_parallel_gemms']))

    def test_staged_dflash_keeps_numerics_and_splits_mlp(self):
        c = Config(schedule="rolled-staged", dtype="float32", hidden_size=256,
                   query_heads=4, kv_heads=2, head_dim=16, intermediate_size=256,
                   isl=16, block_length=16, tensor_parallel=4)
        with tempfile.TemporaryDirectory() as out:
            r = dflash_run(c, out)
        self.assertTrue(r["passed"])
        self.assertIn("mlp_down", str(r["phase_boundaries"]))

    def test_mamba_independent_channel_state_feedback(self):
        with tempfile.TemporaryDirectory() as out:
            r = mamba_run(out, length=16, tensor_parallel=2, schedule='scan',
                          hidden_size=256, inner_size=256, state_size=16, dt_rank=16,
                          state_parallel=4)
        self.assertTrue(r['passed'])
        self.assertEqual(r['state_parallel'], 4)
        self.assertTrue(r['checks']['states']['passed'])
        self.assertTrue(r['checks']['prior_states']['passed'])

    def test_mamba_scan_with_parallel_input_output_projections(self):
        with tempfile.TemporaryDirectory() as out:
            r = mamba_run(out, length=16, tensor_parallel=2, schedule='scan',
                          hidden_size=256, inner_size=256, state_size=16, dt_rank=16)
        self.assertTrue(r['passed'])
        self.assertTrue(any(g['degree'] == 2 for g in r['tensor_parallel_gemms']))

if __name__ == '__main__': unittest.main()

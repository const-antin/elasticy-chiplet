"""Compact channel shards preserve state feedback and production outputs."""
import sys
from pathlib import Path
import tempfile
import unittest
ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT/'investigations/mamba-dit-semantics'))
import torch
from unittest.mock import patch
import mamba_layer
from mamba_layer import run

class CompactState(unittest.TestCase):
    def test_diagnostic_and_production_variants(self):
        reports = []
        for diagnostic in (True, False):
            with tempfile.TemporaryDirectory() as out:
                reports.append(run(out, length=16, schedule='scan', tensor_parallel=2,
                                   hidden_size=256, inner_size=256, state_size=16,
                                   dt_rank=16, state_parallel=2,
                                   state_diagnostics=diagnostic))
        for report in reports:
            self.assertTrue(report['passed'])
            self.assertTrue(report['checks']['output']['passed'])
            self.assertTrue(report['checks']['y']['passed'])
        self.assertTrue(reports[0]['checks']['states']['passed'])
        self.assertTrue(reports[0]['checks']['prior_states']['passed'])
        self.assertNotIn('states', reports[1]['checks'])
        self.assertLess(reports[1]['nodes'], reports[0]['nodes'])

    def test_activation_lanes_and_skip_hoist_with_nontrivial_D(self):
        original = mamba_layer.make_inputs
        def inputs(*args, **kwargs):
            p, x = original(*args, **kwargs)
            p['D'] = torch.linspace(-0.7, 0.9, p['D'].numel())
            return p, x
        with patch.object(mamba_layer, 'make_inputs', inputs):
            for output_only in (False, True):
                with tempfile.TemporaryDirectory() as out:
                    r = run(out, length=16, schedule='scan', tensor_parallel=4,
                            hidden_size=256, inner_size=384, state_size=16,
                            dt_rank=16, state_parallel=3, activation_parallel=4,
                            precompute_skip=True, output_only=output_only)
                self.assertTrue(r['passed'])
                self.assertTrue(r['checks']['output']['passed'])
                if not output_only:
                    self.assertTrue(r['checks']['states']['passed'])
                    self.assertTrue(r['checks']['prior_states']['passed'])
                else:
                    self.assertEqual(list(r['checks']), ['output'])

    def test_deferred_gate_and_update_with_generic_skip_weights(self):
        original = mamba_layer.make_inputs
        def inputs(*args, **kwargs):
            p, x = original(*args, **kwargs)
            p['D'] = torch.linspace(-0.7, 0.9, p['D'].numel())
            return p, x
        with patch.object(mamba_layer, 'make_inputs', inputs):
            with tempfile.TemporaryDirectory() as out:
                r = run(out, length=16, schedule='scan', tensor_parallel=4,
                        hidden_size=256, inner_size=256, state_size=16, dt_rank=16,
                        state_parallel=4, activation_parallel=4, delta_parallel=4,
                        balanced_conv=True, defer_gating=True,
                        precompute_update=True, gate_parallel=2)
        self.assertTrue(r['passed'])
        self.assertTrue(r['checks']['states']['passed'])
        self.assertTrue(r['checks']['prior_states']['passed'])
        self.assertTrue(r['checks']['output']['passed'])

    def test_compact_staged_decay_with_generic_skip_weights(self):
        original = mamba_layer.make_inputs
        def inputs(*args, **kwargs):
            p, x = original(*args, **kwargs)
            p['D'] = torch.linspace(-0.7, 0.9, p['D'].numel())
            return p, x
        with patch.object(mamba_layer, 'make_inputs', inputs):
            with tempfile.TemporaryDirectory() as out:
                r = run(out, length=16, schedule='scan', tensor_parallel=4,
                        hidden_size=256, inner_size=384, state_size=16, dt_rank=16,
                        state_parallel=4, activation_parallel=8, delta_parallel=4,
                        balanced_conv=True, defer_gating=True, precompute_update=True,
                        gate_parallel=4, projection_output_shards=True, norm_parallel=4,
                        conv_parallel=2, separate_conv_activation=True,
                        separate_decay_stage=True, decay_parallel=3,
                        compact_loop_frames=True)
        self.assertTrue(r['passed'])
        for checkpoint in ('states', 'prior_states', 'y', 'output'):
            self.assertTrue(r['checks'][checkpoint]['passed'])

    def test_eight_output_projection_lanes_with_generic_skip_weights(self):
        original = mamba_layer.make_inputs
        def inputs(*args, **kwargs):
            p, x = original(*args, **kwargs)
            p['D'] = torch.linspace(-0.7, 0.9, p['D'].numel())
            return p, x
        with patch.object(mamba_layer, 'make_inputs', inputs):
            with tempfile.TemporaryDirectory() as out:
                r = run(out, length=16, schedule='scan', tensor_parallel=4,
                        hidden_size=256, inner_size=384, state_size=16, dt_rank=16,
                        state_parallel=4, activation_parallel=8, delta_parallel=4,
                        balanced_conv=True, defer_gating=True, precompute_update=True,
                        gate_parallel=4, projection_output_shards=True, norm_parallel=4,
                        conv_parallel=2, separate_conv_activation=True,
                        compact_loop_frames=True, output_projection_parallel=8)
        self.assertTrue(r['passed'])
        for checkpoint in ('states', 'prior_states', 'y', 'output'):
            self.assertTrue(r['checks'][checkpoint]['passed'])

if __name__ == '__main__': unittest.main()

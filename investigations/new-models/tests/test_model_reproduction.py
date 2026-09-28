"""Cached replay provenance must cover loaded Bluesim code, not only launchers."""
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

SOURCE=Path(__file__).resolve().parents[1]/'reproduce_selected_models.py'
spec=importlib.util.spec_from_file_location('reproduction',SOURCE)
runner=importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)

class CachedModelIdentityTest(unittest.TestCase):
    def test_shared_library_change_is_detected_with_unchanged_launcher(self):
        with tempfile.TemporaryDirectory() as temp:
            node=Path(temp)/'node'
            node.write_text('#!/bin/sh\nexec bluesim "$0.so"\n')
            library=Path(str(node)+'.so')
            library.write_bytes(b'first compiled model')
            config={'nodes':[{'model':str(node)},{'model':str(node)}]}
            before=runner.cached_model_hashes(config)
            library.write_bytes(b'different compiled model')
            after=runner.cached_model_hashes(config)
            self.assertEqual(before[str(node)],after[str(node)])
            self.assertNotEqual(before[str(library)],after[str(library)])
            self.assertEqual(len(before),2)

    def test_bluesim_launcher_requires_its_library(self):
        with tempfile.TemporaryDirectory() as temp:
            node=Path(temp)/'node'
            node.write_text('#!/bin/sh\nexec bluesim "$0.so"\n')
            with self.assertRaises(FileNotFoundError):
                runner.cached_model_hashes({'nodes':[{'model':str(node)}]})

    def test_native_executable_does_not_require_a_companion(self):
        with tempfile.TemporaryDirectory() as temp:
            node=Path(temp)/'node'
            node.write_bytes(b'\x7fELF standalone executable')
            hashes=runner.cached_model_hashes({'nodes':[{'model':str(node)}]})
            self.assertEqual(hashes,{str(node):runner.digest(node)})

class PlacementEnvironmentTest(unittest.TestCase):
    def captured_environment(self, placement_env):
        flags = {
            'HWSIM_REPLAY_MMU_CONTEXT': '99', 'HWSIM_REPLAY_MMU_COUNT': '99',
            'HWSIM_PACK_CONTEXT_RESERVATIONS': '{"5":{"PMU":99}}',
            'HWSIM_PACK_SNAPSHOT_OUT': '/unrelated/output.json',
            'HWSIM_PACK_REPLAY_SNAPSHOT': '/unrelated/input.json',
            'HWSIM_PACK_REPAIR_INCUMBENT': '1',
            'HWSIM_PLACER_TRACE_VOLUMES': '/unrelated/trace.json',
            'HWSIM_PLACER_CARRY_TRAFFIC': '1', 'HWSIM_SEPARATE_META_CONTEXT': '99',
        }
        with tempfile.TemporaryDirectory() as temp:
            work = Path(temp)
            config = work/'placement/graph/PackedConfigs.bsv'
            config.parent.mkdir(parents=True)
            config.write_text('test config')
            spec = dict(runner.MODELS['mamba'], placement_env=placement_env)
            with patch.dict(runner.os.environ, flags, clear=True), \
                 patch.dict(runner.MODELS, {'mamba': spec}), \
                 patch.object(runner, 'graph_path', return_value=work/'graph.pb'), \
                 patch.object(runner, 'invoke') as invoke:
                runner.place('mamba', work, 'unused-compiler', 1)
                return invoke.call_args.kwargs['env'], flags

    def test_baseline_ignores_ambient_experimental_placement_flags(self):
        env, flags = self.captured_environment({})
        for key in flags:
            self.assertNotIn(key, env)

    def test_explicit_selected_placement_flags_are_applied(self):
        selected = {'HWSIM_REPLAY_MMU_CONTEXT': '5', 'HWSIM_REPLAY_MMU_COUNT': '6',
                    'HWSIM_PACK_CONTEXT_RESERVATIONS': '{"5":{"PMU":6,"MMU":1}}',
                    'HWSIM_PACK_REPLAY_SNAPSHOT': '/pinned/incumbent.json',
                    'HWSIM_PACK_REPAIR_INCUMBENT': '1'}
        env, _ = self.captured_environment(selected)
        for key, value in selected.items():
            self.assertEqual(env[key], value)

if __name__=='__main__':unittest.main()

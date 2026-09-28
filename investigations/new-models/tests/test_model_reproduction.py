"""Cached replay provenance must cover loaded Bluesim code, not only launchers."""
import importlib.util
from pathlib import Path
import tempfile
import unittest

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

if __name__=='__main__':unittest.main()

"""Large file IDs must use real Bluesim file handles without truncation."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
DAM = HERE.parents[1]
ELASTICY = DAM.parents[1]

class AddressImageTest(unittest.TestCase):
    def test_large_ids_round_trip_through_production_adapter(self):
        bsc = os.environ.get('BSC') or shutil.which('bsc')
        self.assertIsNotNone(bsc)
        with tempfile.TemporaryDirectory(prefix='dam-paths-', dir='/tmp') as directory:
            out = Path(directory)
            paths = sorted({str(p.parent) for p in (ELASTICY / 'src').rglob('*.bsv')})
            common = ['-sim', '-cpp', '-Xcpp', '-Wno-invalid-pp-token', '-D', 'SIM_SCALAR_BITS=1', '-D', 'DAM_RUNTIME_KNOBS',
                      '-bdir', str(out), '-simdir', str(out), '-info-dir', str(out),
                      '-p', ':'.join(['+', str(HERE), *paths])]
            commands = [
                [bsc, *common, '-u', '-g', 'mkAddressImageHarness', str(HERE/'AddressImageHarness.bsv')],
                ['c++', '-std=c++17', '-O2', '-fPIC', '-DDAM_BLUESIM_FILE_PATHS', '-c',
                 str(DAM/'node/native/node_bridge.cpp'), '-o', str(out/'bridge.o')],
                [bsc, *common, '-e', 'mkAddressImageHarness', '-o', str(out/'test'), str(out/'bridge.o')],
                [str(out/'test')],
            ]
            for command in commands:
                result = subprocess.run(command, cwd=out, env=dict(os.environ, LC_ALL='C'), text=True, stdout=subprocess.PIPE,
                                        stderr=subprocess.STDOUT, timeout=180)
                self.assertEqual(result.returncode, 0, result.stdout[-12000:])
            self.assertIn('ADDRESS_IMAGE_SUCCESS', result.stdout)
            for file_id in [511, 512, 5350, 2147483647]:
                self.assertEqual((out/f'{file_id}.hex').read_text(), f'{file_id:08x}\n')
            self.assertFalse((out/'0.hex').exists(), 'ID 512 must not wrap to zero')

    def test_existing_addressed_io_and_ragged_semantics(self):
        bsc = os.environ.get('BSC') or shutil.which('bsc')
        for native_paths in [False, True]:
            with self.subTest(native_paths=native_paths), tempfile.TemporaryDirectory(prefix='dam-file-io-', dir='/tmp') as directory:
                out = Path(directory)
                paths = sorted({str(p.parent) for p in (ELASTICY/'src').rglob('*.bsv')})
                common = ['-sim', '-cpp', '-Xcpp', '-Wno-invalid-pp-token', '-D', 'SIM_SCALAR_BITS=1',
                          '-bdir', str(out), '-simdir', str(out), '-info-dir', str(out),
                          '-p', ':'.join(['+', *paths])]
                objects = []
                if native_paths:
                    common += ['-D', 'DAM_RUNTIME_KNOBS']
                    subprocess.run(['c++', '-std=c++17', '-O2', '-fPIC', '-DDAM_BLUESIM_FILE_PATHS',
                                    '-c', str(DAM/'node/native/node_bridge.cpp'), '-o', str(out/'bridge.o')], check=True)
                    objects = [str(out/'bridge.o')]
                commands = [
                    [bsc, *common, '-u', '-g', 'mkAddressStreamFileTest',
                     str(ELASTICY/'test/SCU/elements/AddressStreamFileTest.bsv')],
                    [bsc, *common, '-e', 'mkAddressStreamFileTest', '-o', str(out/'test'), *objects],
                    [str(out/'test')],
                ]
                for command in commands:
                    result = subprocess.run(command, cwd=out, env=dict(os.environ, LC_ALL='C'),
                                            text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=240)
                    self.assertEqual(result.returncode, 0, result.stdout[-12000:])
                self.assertIn('PASS AddressStreamFile addressed read/write/selector width/ragged table', result.stdout)

if __name__ == '__main__':
    unittest.main()

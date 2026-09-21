#!/usr/bin/env python3
"""Exercise production v6 declarations through actual Bluesim wide BDPI calls.

This drives damBegin, so it is the merged frame: the v5 transport descriptor
in the hello plus the off-chip grants word in every request header.
"""
import os
from pathlib import Path
import shutil
import socket
import struct
import subprocess
import tempfile
import unittest

from test_node_transport import MAGIC, words

HERE = Path(__file__).resolve().parent
DAM = HERE.parents[1]
ELASTICY = DAM.parents[1]


class NodeBluesimV4Test(unittest.TestCase):
    def run_mode(self, hybrid, scalar_bits=4):
        bsc = os.environ.get('BSC') or shutil.which('bsc')
        self.assertIsNotNone(bsc)
        with tempfile.TemporaryDirectory(prefix='d4b-', dir='/tmp') as directory:
            out = Path(directory)
            paths = sorted({str(p.parent) for p in (ELASTICY / 'src').rglob('*.bsv')})
            common = ['-sim', '-cpp', '-aggressive-conditions', '-Xcpp', '-Wno-invalid-pp-token',
                      '-D', f'SIM_SCALAR_BITS={scalar_bits}', '-D', 'CHIPLET_SYSTEM', '-D', 'CHIPLET_GRID_N=2',
                      '-D', 'CHIPLET_GRID_X=2', '-D', 'CHIPLET_GRID_Y=2',
                      '-bdir', str(out), '-simdir', str(out), '-info-dir', str(out),
                      '-p', ':'.join(['+', str(HERE), str(DAM / 'node'), *paths])]
            if hybrid:
                common += ['-D', 'HYBRID_VC']
            env = dict(os.environ, LC_ALL='C')
            with (out / 'build.log').open('w') as log:
                commands = [
                    [bsc, *common, '-u', '-g', 'mkNodeProtocolV4Harness', str(HERE / 'NodeProtocolV4Harness.bsv')],
                    ['c++', '-std=c++17', '-O2', '-fPIC', '-c', str(DAM / 'node/native/node_bridge.cpp'), '-o', str(out / 'bridge.o')],
                    [bsc, *common, '-e', 'mkNodeProtocolV4Harness', '-o', str(out / 'node'), str(out / 'bridge.o')],
                ]
                for command in commands:
                    result = subprocess.run(command, cwd=out, env=env, stdout=log, stderr=subprocess.STDOUT, timeout=120)
                    self.assertEqual(result.returncode, 0, (out / 'build.log').read_text()[-8000:])
            db = (1364 if scalar_bits == 4 else 602) if hybrid else (1088 if scalar_bits == 4 else 326)
            dw, lanes = (db+31)//32, 110 if hybrid else 44
            descriptor = ([1, db, 472, 4, 2, 2, 4, 2, 2] if hybrid else
                          [0, db, 30, 0, 0, 0, 0, 2, 2])
            with socket.socket(socket.AF_UNIX) as listener:
                path = out / 's'
                listener.bind(str(path))
                listener.listen(1)
                listener.settimeout(10)
                with (out / 'run.log').open('w') as log:
                    child = subprocess.Popen([str(out / 'node')], cwd=out,
                                             env=dict(env, DAM_NODE_SOCKET=str(path)), stdout=log, stderr=subprocess.STDOUT)
                    try:
                        try:
                            conn, _ = listener.accept()
                        except TimeoutError:
                            self.fail('worker did not connect: ' + (out / 'run.log').read_text())
                        with conn:
                            conn.settimeout(10)
                            self.assertEqual(words(conn, 16), (MAGIC, 6, lanes, dw, 256, 5, 6, *descriptor))
                            nm = (lanes + 31) // 32
                            conn.sendall(struct.pack(f'<{9+nm}I', 4, 4, 0, nm, 0, *([0] * nm), 5, 6, 0, 0))
                            self.assertEqual(words(conn, 6+nm), (MAGIC, 0, 0, 32, nm, 0, *([0] * nm)))
                            indices = [0, 21, 22, 43, 44, 65, 66, 87, 88, 109] if hybrid else [0, 21, 22, 43]
                            masks = [sum(1 << (lane % 32) for lane in indices if lane // 32 == w) for w in range(nm)]
                            entries = []
                            for lane in indices:
                                bits = (db if lane < 22 else 472 if lane < 88 else 7) if hybrid else (db if lane < 22 else 30)
                                payload = [0] * dw
                                payload[0] = 3
                                payload[(bits-1)//32] |= 1 << ((bits-1) % 32)
                                entries.append((lane, payload))
                            request = [0, 0, len(entries), nm, 0, *masks]
                            for lane, payload in entries:
                                request += [lane, *payload]
                            conn.sendall(struct.pack(f'<{len(request)}I', *request))
                            self.assertEqual(words(conn, 6+nm), (MAGIC, 1, 0, 1, nm, len(entries), *masks))
                            for lane, payload in entries:
                                self.assertEqual(words(conn, dw+1), (lane, *payload))
                            conn.sendall(struct.pack(f'<{5+nm}I', 3, 0, 0, nm, 0, *([0] * nm)))
                            self.assertEqual(child.wait(timeout=10), 0)
                    finally:
                        if child.poll() is None:
                            child.kill()
                            child.wait()
                self.assertNotIn('FAIL', (out / 'run.log').read_text())

    def test_legacy_v4_full_width(self):
        self.run_mode(False)

    def test_hybrid_v4_all_planes(self):
        self.run_mode(True)

    def test_scalar1_minimal_envelopes(self):
        self.run_mode(False, 1)
        self.run_mode(True, 1)


if __name__ == '__main__':
    unittest.main()

"""Native transport coordinate envelope; hardware also checks its own extent."""
import os
from pathlib import Path
import socket
import struct
import subprocess
import tempfile
import unittest
from test_node_transport import MAGIC, words

DAM = Path(__file__).resolve().parents[2]
SOURCE = r"""
#include <cstdint>
#include <cstdlib>
extern "C" void node_begin_v9(uint32_t*, uint32_t, uint32_t, uint32_t, uint32_t,
    uint32_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t,
    uint32_t, uint32_t, uint32_t, uint32_t, uint32_t);
extern "C" void node_begin_v8(uint32_t*, uint32_t, uint32_t, uint32_t, uint32_t,
    uint32_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t,
    uint32_t, uint32_t, uint32_t, uint32_t, uint32_t);
extern "C" uint64_t node_location();
extern "C" void node_end(uint64_t, uint32_t, const uint32_t*, const uint32_t*);
int main() {
    auto begin = std::getenv("OLD_PROTOCOL") ? node_begin_v8 : node_begin_v9;
    for (uint64_t cycle=0;; ++cycle) {
        uint32_t command[66]{}, mask[32]{};
        begin(command, 19, 256, 9, 10, 1, 607, 481, 5, 2, 2, 5, 8, 8, 0, 0, 0);
        if (command[0] != 4) return 1;
        (void) node_location();
        node_end(cycle, 32, mask, mask);
    }
}
"""

class NodeCoordinatesTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix='dam-coord-', dir='/tmp')
        cls.root = Path(cls.temp.name)
        source = cls.root/'fake.cpp'
        source.write_text(SOURCE)
        cls.binary = cls.root/'fake'
        subprocess.run(['c++', '-std=c++17', '-Wall', '-Wextra', '-Werror',
                        str(DAM/'node/native/node_bridge.cpp'), str(source), '-o', str(cls.binary)], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def test_envelope_and_legacy_bounds(self):
        cases = [(9, 63, 70, True), (9, 119, 118, True),
                 (9, 120, 118, False), (9, 119, 119, False),
                 (8, 55, 54, True), (8, 63, 40, False)]
        for index, (version, x, y, accepted) in enumerate(cases):
            with self.subTest(version=version, x=x, y=y):
                path = self.root/f's{index}'
                with socket.socket(socket.AF_UNIX) as server:
                    server.bind(str(path)); server.listen(1); server.settimeout(5)
                    env = dict(os.environ, DAM_NODE_SOCKET=str(path))
                    if version == 8: env['OLD_PROTOCOL'] = '1'
                    child = subprocess.Popen([str(self.binary)], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                    try:
                        conn, _ = server.accept()
                        with conn:
                            conn.settimeout(5)
                            self.assertEqual(words(conn, 18)[:2], (MAGIC, version))
                            request = [4, 7, 0, 6, 0] + [0]*6 + [x, y, 0, 0, 0, 0, 0]
                            conn.sendall(struct.pack('<18I', *request))
                            if accepted:
                                self.assertEqual(words(conn, 12)[3], 32)
                                conn.sendall(struct.pack('<11I', 3, 0, 0, 6, 0, *([0]*6)))
                            else:
                                with self.assertRaises(EOFError): words(conn, 12)
                        _, error = child.communicate(timeout=5)
                        self.assertEqual(child.returncode, 0 if accepted else 2, error)
                        if not accepted: self.assertIn(b'location exceeds coordinate capacity', error)
                    finally:
                        if child.poll() is None: child.kill(); child.communicate()

if __name__ == '__main__': unittest.main()

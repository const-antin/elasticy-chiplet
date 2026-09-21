#!/usr/bin/env python3
"""Socket-level coverage for protocol-v4 native bridge framing."""
import os
from pathlib import Path
import socket
import struct
import subprocess
import tempfile
import unittest

TESTS = Path(__file__).resolve().parent
ROOT = TESTS.parents[1]
MAGIC = 0x43484C54


def read_words(sock, count):
    data = b''
    while len(data) < count * 4:
        part = sock.recv(count * 4 - len(data))
        if not part:
            raise EOFError('peer closed')
        data += part
    return struct.unpack(f'<{count}I', data)


def send_words(sock, values):
    sock.sendall(struct.pack(f'<{len(values)}I', *values))


class NodeV4NativeTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix='d4-', dir='/tmp')
        cls.directory = Path(cls.temp.name)
        cls.session_count = 0
        cls.worker = cls.directory / 'node-v4'
        subprocess.run(['c++', '-std=c++17', '-Wall', '-Wextra', '-Werror',
                        str(ROOT / 'node/native/node_bridge.cpp'),
                        str(TESTS / 'node_fake_v4.cpp'), '-o', str(cls.worker)], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def session(self, hybrid=False, mutate=False, unack=False, bad_output=False):
        type(self).session_count += 1
        path = self.directory / f's{self.session_count}.sock'
        listener = socket.socket(socket.AF_UNIX)
        listener.bind(str(path))
        listener.listen(1)
        listener.settimeout(3)
        env = dict(os.environ, DAM_NODE_SOCKET=str(path))
        if hybrid:
            env['DAM_TEST_HYBRID'] = '1'
        if mutate:
            env['DAM_TEST_MUTATE'] = '1'
        if unack:
            env['DAM_TEST_UNACK'] = '1'
        if bad_output:
            env['DAM_TEST_BAD_OUTPUT'] = '1'
        child = subprocess.Popen([str(self.worker)], env=env,
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        conn, _ = listener.accept()
        conn.settimeout(3)
        self.addCleanup(lambda: path.unlink(missing_ok=True))
        self.addCleanup(listener.close)
        self.addCleanup(lambda: (child.kill(), child.communicate()) if child.poll() is None else None)
        self.addCleanup(conn.close)
        self.assertEqual(read_words(conn, 16),
                         (MAGIC, 5, 190 if hybrid else 76, 43 if hybrid else 34,
                          64, 9, 10, 1 if hybrid else 0, 1364 if hybrid else 1088,
                          472 if hybrid else 30, 4 if hybrid else 0, 2 if hybrid else 0,
                          2 if hybrid else 0, 4 if hybrid else 0, 2, 2))
        lanes = 190 if hybrid else 76
        masks = (lanes + 31) // 32
        send_words(conn, [4, 4, 0, masks] + [0] * masks + [0, 0, 0, 0])
        self.assertEqual(read_words(conn, 6 + masks),
                         (MAGIC, 0, 0, 32, masks, 0) + (0,) * masks)
        return conn, child

    def test_full_legacy_and_hybrid_planes_cross_word_masks(self):
        for hybrid in [False, True]:
            with self.subTest(hybrid=hybrid):
                conn, _ = self.session(hybrid)
                lanes = 190 if hybrid else 76
                words = 43 if hybrid else 34
                masks = (lanes + 31) // 32
                selected = [0, 31, 32, 63, 64, 75]
                if hybrid:
                    selected += [76, 114, 152, 189]
                ready = [0] * masks
                records = []
                for lane in selected:
                    ready[lane // 32] |= 1 << (lane % 32)
                    plane = lane // 38
                    bits = (1364 if plane == 0 else 7 if plane == 4 else 472) if hybrid else (1088 if plane == 0 else 30)
                    payload = [0] * words
                    payload[(bits - 1) // 32] = 1 << ((bits - 1) % 32)
                    records += [lane] + payload
                send_words(conn, [0, 0, len(selected), masks] + ready + records)
                header = read_words(conn, 6 + masks)
                self.assertEqual(header, (MAGIC, 1, 0, 1, masks, len(selected)) + tuple(ready))
                self.assertEqual(read_words(conn, len(records)), tuple(records))

    def test_rejects_partial_and_full_word_padding_and_descriptor_change(self):
        for hybrid, lane, index, bad_word in [(False, 38, 0, 1 << 30),
                                              (True, 38, 14, 1 << 24),
                                              (True, 152, 0, 1 << 7),
                                              (True, 76, 15, 1),
                                              (True, 0, 42, 1 << 20)]:
            with self.subTest(hybrid=hybrid, lane=lane, index=index):
                conn, child = self.session(hybrid)
                masks = 6 if hybrid else 3
                words = 43 if hybrid else 34
                payload = [0] * words
                payload[index] = bad_word
                send_words(conn, [0, 0, 1, masks] + [0] * masks + [lane] + payload)
                _, stderr = child.communicate(timeout=3)
                self.assertEqual(child.returncode, 2, stderr)
        conn, child = self.session(mutate=True)
        _, stderr = child.communicate(timeout=3)
        self.assertEqual(child.returncode, 2, stderr)

    def test_rejects_duplicate_hybrid_lane_unacknowledged_input_and_bad_output(self):
        for failure in ['duplicate', 'unack', 'output']:
            with self.subTest(failure=failure):
                conn, child = self.session(hybrid=True, unack=failure == 'unack',
                                           bad_output=failure == 'output')
                lane = 38
                masks = [0] * 6
                masks[lane // 32] = 1 << (lane % 32)
                record = [lane] + [0] * 43
                if failure == 'duplicate':
                    send_words(conn, [0, 0, 2, 6] + masks + record + record)
                else:
                    send_words(conn, [0, 0, 1, 6] + masks + record)
                _, stderr = child.communicate(timeout=3)
                self.assertEqual(child.returncode, 2, stderr)


if __name__ == '__main__':
    unittest.main()

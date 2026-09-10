#!/usr/bin/env python3
"""Exercise protocol v3 at 76 lanes without compiling a chiplet model."""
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


def words(sock, count):
    result = b''
    while len(result) < 4*count:
        data = sock.recv(4*count-len(result))
        if not data:
            raise EOFError('peer closed')
        result += data
    return struct.unpack(f'<{count}I', result)


class NodeTransportTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix='dam-node-transport-')
        cls.directory = Path(cls.temp.name)
        cls.worker = cls.directory / 'node-fake'
        subprocess.run(['c++', '-std=c++17', '-Wall', '-Wextra', '-Werror',
                        str(ROOT / 'node/native/node_bridge.cpp'), str(TESTS / 'node_fake.cpp'),
                        '-o', str(cls.worker)], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def test_rust_native_high_lanes_and_malformed_replies(self):
        crate = self.directory / 'driver'
        (crate / 'src').mkdir(parents=True)
        (crate / 'Cargo.toml').write_text('[package]\nname="node-transport-test"\nversion="0.1.0"\nedition="2021"\n[dependencies]\nanyhow="1"\n')
        source = (TESTS / 'node_transport_driver.rs').read_text().replace('../../runtime/src/node_worker.rs', str(ROOT / 'runtime/src/node_worker.rs'))
        (crate / 'src/main.rs').write_text(source)
        for name in ['bad_magic', 'bad_mask', 'bad_lane', 'bad_cycle', 'bad_padding', 'bad_ack', 'early_close', 'bad_output_padding', 'duplicate_output', 'unready_output']:
            script = self.directory / name
            script.write_text('''#!/usr/bin/env python3
import os,socket,struct,time
s=socket.socket(socket.AF_UNIX);s.connect(os.environ['DAM_NODE_SOCKET'])
def send(w):s.sendall(struct.pack('<%dI'%len(w),*w))
def read(n):
 b=b''
 while len(b)<4*n:b+=s.recv(4*n-len(b))
 return struct.unpack('<%dI'%n,b)
send([0x43484c54,3,76,34,64,9,10]);read(9)
send([0x43484c54,0,0,32,3,0,0,0,0]);read(7)
name=os.path.basename(__file__)
r=[0x43484c54,1,0,1,3,0,0,0,0]
if name=='bad_magic':r[0]=0
if name=='bad_mask':r[4]=2
if name=='bad_lane':r[5]=1;r += [76]
if name=='bad_cycle':r[1]=3
if name=='bad_padding':r[8]=1<<31
if name=='bad_ack':r[3]=9
if name=='bad_output_padding':r[5]=1;r += [0]+[0]*33+[1<<31]
if name=='duplicate_output':r[5]=2;r += ([0]+[0]*34)*2
if name=='unready_output':r[5]=1;r += [1]+[0]*34
if name=='early_close':s.close()
else:send(r)
time.sleep(60)
''')
            script.chmod(0o755)
        subprocess.run(['cargo', 'run', '--offline', '--manifest-path', str(crate / 'Cargo.toml'),
                        '--', str(self.directory)], check=True, timeout=120)

    def test_native_rejects_bad_frames_after_location(self):
        frames = [
            [0, 0, 1, 3, 0, 0, 0, 76],
            [0, 0, 2, 3, 0, 0, 0, 64] + [0]*34 + [64],
            [0, 0, 77, 3],
            [0, 0, 0, 2],
            [0, 0, 0, 3, 0, 0, 1 << 31],
            [1, 44, 0, 3],
            [4, 2, 0, 3, 0, 0, 0],
            [0, 0, 1, 3, 0, 0, 0, 64] + [0]*33 + [1 << 31],
        ]
        for i, frame in enumerate(frames):
            with self.subTest(frame=frame[:7]):
                path = self.directory / f's{i}'
                with socket.socket(socket.AF_UNIX) as listener:
                    listener.bind(str(path));listener.listen(1);listener.settimeout(3)
                    child = subprocess.Popen([str(self.worker)], env=dict(os.environ, DAM_NODE_SOCKET=str(path)),
                                             stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                    try:
                        conn, _ = listener.accept()
                        with conn:
                            conn.settimeout(3)
                            self.assertEqual(words(conn,7),(MAGIC,3,76,34,64,9,10))
                            conn.sendall(struct.pack('<9I',4,2,0,3,0,0,0,0,0))
                            self.assertEqual(words(conn,9),(MAGIC,0,0,32,3,0,0,0,0))
                            conn.sendall(struct.pack(f'<{len(frame)}I',*frame))
                            _, stderr=child.communicate(timeout=3)
                            self.assertEqual(child.returncode,2,stderr)
                            self.assertIn(b'node transport:',stderr)
                    finally:
                        if child.poll() is None:child.kill();child.communicate()
                path.unlink()


if __name__ == '__main__':
    unittest.main()

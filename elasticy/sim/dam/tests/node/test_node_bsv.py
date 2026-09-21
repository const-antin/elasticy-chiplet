#!/usr/bin/env python3
"""Verify production GRID_N=4 types and real 76-lane Bluesim BDPI masks."""
import os
from pathlib import Path
import shutil
import socket
import struct
import subprocess
import tempfile
import unittest
from test_node_transport import words, MAGIC

HERE=Path(__file__).resolve().parent
ROOT=HERE.parents[1]
ELASTICY=ROOT.parents[1]


class NodeBluesimTest(unittest.TestCase):
    def test_grid4_real_bdpi_above_64_lanes(self):
        bsc=os.environ.get('BSC') or shutil.which('bsc')
        self.assertIsNotNone(bsc)
        with tempfile.TemporaryDirectory(prefix='node-bsv-') as directory:
            out=Path(directory)
            paths=sorted({str(p.parent) for p in (ELASTICY/'src').rglob('*.bsv')})
            common=['+RTS','-K256M','-RTS','-sim','-cpp','-aggressive-conditions','-Xcpp','-Wno-invalid-pp-token',
                    '-D','SIM_SCALAR_BITS=1','-D','CHIPLET_SYSTEM','-D','CHIPLET_GRID_N=4','-D','CHIPLET_GRID_X=2','-D','CHIPLET_GRID_Y=2',
                    '-bdir',str(out),'-simdir',str(out),'-info-dir',str(out),'-p',':'.join(['+',str(HERE),*paths])]
            env=dict(os.environ,LC_ALL='C')
            with (out/'build.log').open('w') as log:
                for args in [[bsc,*common,'-u','-g','mkNodeProtocolHarness',str(HERE/'NodeProtocolHarness.bsv')],
                             ['c++','-std=c++17','-O2','-fPIC','-c',str(ROOT/'node/native/node_bridge.cpp'),'-o',str(out/'bridge.o')],
                             [bsc,*common,'-e','mkNodeProtocolHarness','-o',str(out/'node'),str(out/'bridge.o')]]:
                    result = subprocess.run(args,cwd=out,env=env,stdout=log,stderr=subprocess.STDOUT)
                    if result.returncode:
                        log.flush()
                        self.fail((out/'build.log').read_text()[-8000:])
            path=out/'s'
            with socket.socket(socket.AF_UNIX) as listener:
                listener.bind(str(path));listener.listen(1);listener.settimeout(10)
                with (out/'run.log').open('w') as log:
                    child=subprocess.Popen([str(out/'node')],cwd=out,env=dict(env,DAM_NODE_SOCKET=str(path)),stdout=log,stderr=subprocess.STDOUT)
                    try:
                        conn,_=listener.accept()
                        with conn:
                            conn.settimeout(10)
                            self.assertEqual(words(conn,7),(MAGIC,5,76,34,256,9,10))
                            # opcode, count, inputs, mask words, off-chip grants, masks, x, y, corner
                            conn.sendall(struct.pack('<12I',4,4,0,3,0,0,0,0,9,10,3,4))
                            self.assertEqual(words(conn,9),(MAGIC,0,0,32,3,0,0,0,0))
                            lanes=[0,31,32,63,64,75]
                            masks=[0x80000001,0x80000001,0x00000801]
                            data=[0xf1230000+i for i in range(33)]+[0x31230021]
                            frame=[0,0,len(lanes),3,0,*masks]
                            for lane in lanes:frame += [lane,*data]
                            conn.sendall(struct.pack(f'<{len(frame)}I',*frame))
                            self.assertEqual(words(conn,9),(MAGIC,1,0,1,3,6,*masks))
                            for lane in lanes:self.assertEqual(words(conn,35),(lane,*data))
                            conn.sendall(struct.pack('<8I',3,0,0,3,0,0,0,0))
                            self.assertEqual(child.wait(timeout=10),0)
                    finally:
                        if child.poll() is None:child.kill();child.wait()
                self.assertNotIn('FAIL',(out/'run.log').read_text())
        print('PASS actual GRID_N=4 type widths and Bluesim BDPI lanes0/31/32/63/64/75')


if __name__=='__main__':unittest.main()

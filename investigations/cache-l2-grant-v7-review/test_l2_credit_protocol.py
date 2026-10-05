#!/usr/bin/env python3
from pathlib import Path
import os,socket,struct,subprocess,sys,json,hashlib,argparse,shutil,tempfile


def verify_assets():
    here=Path(__file__).resolve().parent
    manifest=json.loads((here/'asset-manifest.json').read_text())
    for name,item in manifest['files'].items():
        path=here/name
        if not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest()!=item['sha256'] or path.stat().st_size!=item['bytes']:
            raise ValueError('Review asset changed: '+name)


def verify_v7_sources(root):
    manifest=json.loads((Path(__file__).parent/'evidence.json').read_text())
    for name,expected in manifest['required_native_sources'].items():
        path=root/name
        if not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest()!=expected:
            raise ValueError('This reproducer requires the exact corrected v7 source: '+name)


def main():
    parser=argparse.ArgumentParser(description='Verify shared L2 grant decoding through the production bridge and real Bluesim')
    parser.add_argument('--elasticy-root',type=Path,required=True)
    parser.add_argument('--build-dir',type=Path,required=True)
    parser.add_argument('--bsc',default=os.environ.get('BSC') or shutil.which('bsc'))
    args=parser.parse_args()
    verify_assets()
    if not args.bsc:parser.error('bsc is required; install BSC or pass --bsc')
    HERE=Path(__file__).resolve().parent;ELASTICY=args.elasticy_root.resolve();out=args.build_dir.resolve();out.mkdir(parents=True,exist_ok=False)
    verify_v7_sources(ELASTICY)
    paths={str(p.parent) for tree in (ELASTICY/'src',ELASTICY/'bsc-contrib') for p in tree.rglob('*.bsv')};paths.update([str(HERE),str(ELASTICY/'sim/dam/node')])
    selected=shutil.which(args.bsc)
    if not selected:parser.error('requested bsc executable is unavailable')
    bsc=str(Path(selected).absolute());os.environ['PATH']=str(Path(bsc).parent)+':'+os.environ['PATH']
    common=['-sim','-cpp','-aggressive-conditions','-Xcpp','-Wno-invalid-pp-token','-D','SIM_SCALAR_BITS=1','-D','HYBRID_VC','-D','CHIPLET_SYSTEM','-D','CHIPLET_GRID_N=1','-D','CHIPLET_GRID_X=4','-D','CHIPLET_GRID_Y=4','-bdir',str(out),'-simdir',str(out),'-info-dir',str(out),'-p','+:'+':'.join(sorted(paths))]
    with (out/'build.log').open('w') as log:
     for cmd in [[bsc,*common,'-u','-g','mkCacheGrantProtocolHarness',str(HERE/'CacheGrantProtocolHarness.bsv')],['clang++','-std=c++17','-O2','-fPIC','-c',str(ELASTICY/'sim/dam/node/native/node_bridge.cpp'),'-o',str(out/'bridge.o')],[bsc,*common,'-e','mkCacheGrantProtocolHarness','-o',str(out/'node'),str(out/'bridge.o')]]:
      subprocess.run(cmd,cwd=out,stdout=log,stderr=subprocess.STDOUT,check=True)
    def words(sock,n):
     data=b''
     while len(data)<4*n:
      block=sock.recv(4*n-len(data))
      if not block:raise EOFError('worker closed before reply')
      data+=block
     return struct.unpack('<%dI'%n,data)
    with tempfile.TemporaryDirectory(prefix='dam-credit-') as socket_dir, socket.socket(socket.AF_UNIX) as listener:
     path=Path(socket_dir)/'s';listener.bind(str(path));listener.listen(1);listener.settimeout(30)
     with (out/'run.log').open('w') as log:
      child=subprocess.Popen([str(out/'node')],cwd=out,env=dict(os.environ,DAM_NODE_SOCKET=str(path)),stdout=log,stderr=subprocess.STDOUT)
      try:
       conn,_=listener.accept()
       with conn:
        conn.settimeout(30);hello=words(conn,18);assert hello[0]==0x43484c54 and hello[1]==8,hello
        nm=(hello[2]+31)//32;cycle=0;checks=[]
        def frame(op,grants=0):
         nonlocal cycle
         request=[op,7 if op==4 else 0,0,nm,grants&0xffffffff,grants>>32,*([0]*nm)]
         if op==4:request += [0]*7
         conn.sendall(struct.pack('<%dI'%len(request),*request))
         if op==3:return
         reply=words(conn,8+nm);assert reply[:3]==(hello[0],cycle,0),reply;cycle+=1;return reply
        frame(4)
        for reads,writes in [(0,0),(1,0),(0,1),(1,1),(1<<24,1<<4),((1<<28)-1,(1<<28)-1)]:
         reply=frame(0,reads|(writes<<28));checks.append(dict(reads=reads,writes=writes,actual_reads=reply[6],actual_writes=reply[7]));assert (reply[6],reply[7])==(reads,writes),checks[-1]
        frame(3);assert child.wait()==0
        verify_v7_sources(ELASTICY);verify_assets()
       (out/'result.json').write_text(json.dumps(dict(status='PASS',hello=hello,checks=checks,scope='Real production C++ bridge + Bluesim command decoding; client0 and high masks, including the former alias bits'),indent=2)+'\n');print('PASS actual bridge and Bluesim grants',flush=True)
      finally:
       if child.poll() is None:child.wait()


if __name__ == "__main__":
    main()

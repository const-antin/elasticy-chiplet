#!/usr/bin/env python3
"""Real metadata survives mock tensor I/O in both native and process backends."""
import argparse
import json
from pathlib import Path
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[1]


def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--out',type=Path,required=True)
    args=parser.parse_args()
    out=args.out.resolve();out.mkdir(parents=True,exist_ok=False)
    nodes=[];files=[];configs=[]
    for i in range(4):
        metadata=i>=2;write=i%2==1;bits=32 if metadata else 1024
        nodes.append(dict(id=i,kind='AddressStream',metadata_io=metadata))
        files.append(dict(id=i,metadata=metadata,write=write,tile_shape=[16,16]))
        direction='tagged Write {input_idx:2}' if write else 'tagged Read {output_idx:0}'
        configs.append(f'''AddressStreamCfg c_{i}=unpack(0);
 c_{i}.direction={direction}; c_{i}.start=tagged Self;
 c_{i}.shape[7]=8; c_{i}.stride[7]={bits//8};
 c_{i}.bits_per_beat={bits}; c_{i}.file_path_id={i}; c_{i}.scalar_metadata={'True' if metadata else 'False'};
 c_{i}.ragged_extents=genWith(addressStreamDefaultExtent);
 c_{i}.write_advance_rank=tagged Invalid;
 Maybe#(ReconfigurableIOUnitConfig) cfg_{i}=tagged Valid (tagged Tag_AddressStream c_{i});
 Bit#(16384) bits_{i}=zeroExtend(pack(cfg_{i}));
 $display("OPCONFIG {i} %h",bits_{i});''')
    links=[dict(channel=i,source=i,source_port=0,target=i+1,target_port=2) for i in (0,2)]
    graph=out/'graph.json';graph.write_text(json.dumps(dict(schema_version=1,nodes=nodes,files=files,links=links)))
    (out/'OperatorConfigs.bsv').write_text('package OperatorConfigs;\nimport Configs::*; import Types::*; import Vector::*;\n(* synthesize *) module mkOperatorConfigs(Empty);\nrule emit;\n'+ '\n'.join(configs)+'\n$finish(0);\nendrule\nendmodule\nendpackage\n')
    expected=''.join(f'{v:08x}\n' for v in [0x12345678,0xa5,7,0,0xffffffff,3,64,1])
    (out/'2.hex').write_text(expected)
    for backend,threads in [('native',1),('native',4),('process',4)]:
        command=[sys.executable,str(ROOT/'run.py'),str(graph),'--data-dir',str(out),
                 '--tensor-io','mock','--backend',backend,'--threads',str(threads),
                 '--depth','1','--latency','3','--timeout-secs','120','--max-cycles','10000']
        subprocess.run(command,check=True)
        run=Path((out/'latest-run.txt').read_text().strip())
        result=json.loads((run/'result.json').read_text())
        assert result['status']=='complete' and result['mock_tensor_io']
        assert (run/'data/3.hex').read_text()==expected, 'metadata values changed'
        assert not (run/'data/0.hex').exists() and not (run/'data/1.hex').exists(), 'tensor I/O was not mocked'
        assert result['sent'][0]==9 and result['received'][1]==9, 'tensor stream count changed'
        assert max(result['peak_occupancy'])==1
        print(f'PASS {backend} threads={threads}: real metadata, mock tensor I/O; {run}',flush=True)


if __name__=='__main__':main()

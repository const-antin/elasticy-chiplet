#!/usr/bin/env python3
"""Exercise real BSV backpressure, depth bounds, latency and global completion."""
import argparse
import json
from pathlib import Path
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))


def fixture(path, pmu=False, fanout=False):
    path.mkdir(parents=True,exist_ok=False)
    nodes=[dict(id=0,kind='Literal'),dict(id=1,kind='RepeatStatic'),dict(id=2,kind='Printer')]
    cfg=[('ReconfigurableIOUnitConfig','tagged Valid (tagged Tag_AR_Const AR_ConstCfg {output_idx:0, value:7, count:64})'),
         ('ReconfigurableMetaUnitConfig','tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig {input_idx:0,output_idx:0,num_repeats:4})'),
         ('ReconfigurableMetaUnitConfig','tagged Valid (tagged Tag_Printer PrinterConfig {input_idx:0})')]
    links=[dict(channel=0,source=0,source_port=0,target=1,target_port=0),dict(channel=1,source=1,source_port=0,target=2,target_port=0)]
    if pmu:
        nodes[2]=dict(id=2,kind='Bufferize'); nodes.append(dict(id=3,kind='Printer'))
        cfg.insert(2,('ReconfigurableMemoryUnitConfig','''tagged Valid (tagged Tag_Bufferize BufferizeConfig {
          rank:15,data_input_idx:0,token_output_idx:0,token_input_idx:1,data_output_idx:1,
          storage_limit:65535,size_hint:0,evict_priority:tagged Valid 0,accum_rank:tagged Invalid,
          repeat_cfg: RepeatConfig {count:1,rank:15,promotes:False},parallel:tagged Invalid,
          accum_reduces_t_st_level:False,token_promotes_t_st_level:False,passthrough:False,accum_overwrite:False})'''))
        links.append(dict(channel=2,source=2,source_port=1,target=3,target_port=0))
    if fanout:
        if pmu: raise ValueError('choose one smoke topology')
        nodes += [dict(id=3,kind='Broadcast'),dict(id=4,kind='Printer')]
        cfg += [('ReconfigurableMetaUnitConfig','tagged Valid (tagged Tag_Broadcast BroadcastConfig {input_idx:0,output_idx:cons(tagged Valid 0, cons(tagged Valid 1, cons(tagged Invalid, cons(tagged Invalid, nil))))})'), cfg[2]]
        links[0]['target']=3
        links += [dict(channel=2,source=3,source_port=0,target=1,target_port=0),dict(channel=3,source=3,source_port=1,target=4,target_port=0)]
    text='package OperatorConfigs;\nimport Configs::*; import Parameters::*; import Types::*; import Vector::*;\n(* synthesize *) module mkOperatorConfigs(Empty);\nrule emit;\n'
    for i,(ty,value) in enumerate(cfg):
        text+=f'Maybe#({ty}) cfg_{i} = {value};\nBit#(16384) bits_{i} = zeroExtend(pack(cfg_{i}));\n$display("OPCONFIG {i} %h",bits_{i});\n'
    text+='$finish(0);\nendrule\nendmodule\nendpackage\n'
    (path/'OperatorConfigs.bsv').write_text(text)
    (path/'graph.json').write_text(json.dumps(dict(schema_version=1,nodes=nodes,links=links,files=[])))
    return path/'graph.json'


def main():
    p=argparse.ArgumentParser();p.add_argument('--out',type=Path,required=True);p.add_argument('--pmu',action='store_true');p.add_argument('--fanout',action='store_true');a=p.parse_args()
    graph=fixture(a.out.resolve(),a.pmu,a.fanout)
    for depth,latency in [(20,1),(1,3)]:
        command=[sys.executable,str(ROOT/'run.py'),str(graph),'--data-dir',str(graph.parent),
                 '--depth',str(depth),'--latency',str(latency),'--max-cycles','30000','--timeout-secs','120']
        if a.pmu:command+=['--pmu-sets','4']
        subprocess.run(command,check=True)
        run=Path((graph.parent/'latest-run.txt').read_text().strip())
        result=json.loads((run/'result.json').read_text())
        assert result['status']=='complete',result
        assert max(result['peak_occupancy'])<=depth,result
        assert result['received'][3 if a.pmu else 2]==257,result
        if a.fanout: assert result['received'][4]==65 and result['sent'][3]==130,result
        assert result['sent'][0]==65 and result['sent'][1]==257,result
        trace=[json.loads(s) for s in (run/'trace.jsonl').read_text().splitlines()]
        sends=[x for x in trace if x['dir']=='send' and x['node']==0]
        receives=[x for x in trace if x['dir']=='recv' and x['node']==(3 if a.fanout else 1)]
        assert all(r['cycle']>=s['cycle']+latency for s,r in zip(sends,receives)), 'edge latency violated'
        assert result['full_port_cycles'][0]>0, 'backpressure was not exercised'
        if a.pmu:
            logs=(run/'node-2-Bufferize.log').read_text()
            records=[json.loads(s.split('MEMORY_TRAFFIC ',1)[1]) for s in logs.splitlines() if s.startswith('MEMORY_TRAFFIC ')]
            assert records and records[0]['offchip_writes']>0,logs[-2000:]
            assert records[0]['neighbor_store_tiles']==0,records
        print(f'PASS: real hardware, depth={depth}, latency={latency}, pmu={a.pmu}; {run}')

if __name__=='__main__':main()

#!/usr/bin/env python3
"""Re-emit an existing placement with only proven no-ref self targets disabled.

Diagnostic A/B utility: does not run PnR, change payload operations, or mutate
its input. Normal compilation must use internal_pmu_token_channels instead.
"""
import argparse, hashlib, json, re
from pathlib import Path

TARGET = re.compile(r'tagged Valid TargetLoc\{\s*gpid:\s*GlobalPortID\{\s*sid:\s*StreamID\{\s*id:(\d+),\s*compute_type:(\w+)\s*\},\s*pid:\s*(\d+)\s*\},\s*location:\s*Location\{\s*x:\s*fromInteger\((\d+)\),\s*y:\s*fromInteger\((\d+)\)\s*\}\s*\}|tagged Invalid')
BLOCK = re.compile(r'Reconfigurable\w+_Config config_(\d+) =.*?\n };', re.S)
BUFFER = re.compile(r'(pmu\d+):\s*tagged Valid \(tagged Tag_Bufferize BufferizeConfig \{(.*?)passthrough:\s*True\s*\}\)',re.S)

def rewrite(text):
    changed=[]
    def block(m):
        b=m[0]
        own=re.search(r'\n\s*id:\s*StreamID\{\s*id:(\d+),\s*compute_type:\s*(\w+)\s*\}',b)
        loc=re.search(r'placement:\s*tagged Valid Location\{\s*x:\s*fromInteger\((\d+)\),\s*y:\s*fromInteger\((\d+)\)',b)
        buffers=list(BUFFER.finditer(b))
        if not buffers:return b
        if not own or not loc:raise ValueError('missing explicit placement/id')
        line=re.search(r'^\s*targets: (.*)$',b,re.M)
        targets=list(TARGET.finditer(line[1]))[:4]
        edits={}
        for buf in buffers:
            cfg=buf[2]
            def field(name):return int(re.search(r'\b'+name+r':\s*(\d+)',cfg)[1])
            out,inp=field('token_output_idx'),field('token_input_idx')
            target=targets[out]
            if target[0]=='tagged Invalid':continue
            expected=(own[1],own[2],str(inp),loc[1],loc[2])
            if target.groups()!=expected:
                raise ValueError(f'config_{m[1]} {buf[1]} has unsupported external reference target: {target[0]}')
            if out==field('data_output_idx'):
                raise ValueError('reference and data output share a physical target')
            edits[target.start()]=target.end()
            changed.append({'config':int(m[1]),'buffer':buf[1],'location':list(map(int,loc.groups())),
                            'sid':int(own[1]),'compute_type':own[2],'output_port':out,'input_port':inp})
        line_text=line[1]
        for start,end in sorted(edits.items(),reverse=True):
            line_text=line_text[:start]+'tagged Invalid'+line_text[end:]
        return b[:line.start(1)]+line_text+b[line.end(1):]
    return BLOCK.sub(block,text),changed

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('input',type=Path);p.add_argument('output',type=Path);a=p.parse_args()
    if a.input.resolve()==a.output.resolve():raise SystemExit('input must remain unchanged')
    source=a.input.read_text();result,changes=rewrite(source)
    a.output.parent.mkdir(parents=True,exist_ok=True);a.output.write_text(result)
    manifest={'source':str(a.input.resolve()),'output':str(a.output.resolve()),'source_sha256':hashlib.sha256(source.encode()).hexdigest(),
              'output_sha256':hashlib.sha256(result.encode()).hexdigest(),'changes':changes,'scope':'Only configured passthrough reference self-targets changed; payload operations and placement untouched.'}
    a.output.with_suffix('.manifest.json').write_text(json.dumps(manifest,indent=2)+'\n')
    print(json.dumps(manifest,indent=2))

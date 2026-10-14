"""Verify one timed TopK result and dependent expert reads in full-layer BSV logs."""
import json
from pathlib import Path
import re
import subprocess


def audit(out, run):
    manifest=json.loads((out/'step/gpt_oss_layer_manifest.json').read_text())
    cfg=manifest['live_topk']
    ids={s['node_id'] for s in manifest['streams'] if s.get('dispatch')=='runtime expert index'}
    assert ids, 'missing dynamic expert readers'
    starts=[];results=[];first={}
    proc=subprocess.Popen(['rg','--no-filename','TOPK_TRACE|AR_TRACE',*[str(p) for p in sorted(run.glob('chip_*.log'))]],stdout=subprocess.PIPE,text=True)
    for line in proc.stdout:
        if 'event:start' in line:
            starts.append(tuple(map(int,re.search(r'CC:(\d+) event:start k:(\d+) width:(\d+) override:(\d+)',line).groups())))
        elif 'event:result' in line:
            m=re.search(r'CC:(\d+) event:result mask:([0-9a-fA-F]+)',line)
            results.append((int(m[1]),int(m[2],16)))
        elif 'AR_TRACE' in line:
            m=re.search(r'CC:(\d+) file_path_id:(\d+)',line);cc,fid=map(int,m.groups())
            if fid in ids:first[fid]=min(first.get(fid,cc),cc)
    assert proc.wait()==0
    assert len(starts)==len(results)==1, (starts,results)
    start,k,width,override=starts[0];done,mask=results[0]
    assert (k,width)==(cfg['k'],cfg['width']) and mask.bit_count()==k and mask>>width==0
    assert done-start>=k+1, 'result bypassed TopK selection latency'
    if cfg['mock_file'] is not None:
        assert override==1 and mask==int((out/'step'/f"{cfg['mock_file']}.hex").read_text().strip(),16)
    else:assert override==0
    assert set(first)==ids, 'an expert reader never issued a read'
    assert min(first.values())>=done, 'expert weight read preceded live TopK result'
    return dict(passed=True,start_cycle=start,result_cycle=done,selection_to_result_cycles=done-start,
                k=k,width=width,selected_experts=[i for i in range(width) if mask>>i&1],
                simulation_override=bool(override),first_expert_read=min(first.values()),
                expert_reader_count=len(first),scope='Runtime selection dependency and latency, not numerical router validation')

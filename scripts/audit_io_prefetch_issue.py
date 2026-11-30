"""Request-side accounting, not a PMU-full or complete-layer proof.

Trace clocks are raw Bluesim ticks/10. Beginning-of-cycle reservations may
conservatively report unavailable space even when a same-cycle output frees it.
Actual requests take precedence; never label a frontend window as PMU-full.
"""
from pathlib import Path
import argparse, collections, hashlib, json, re

FIELDS = re.compile(r'(\w+)=(-?\d+)')
READ = re.compile(r'\[AR_TRACE CC:(\d+) file_path_id:(\d+) address:(\d+) bits:(\d+)\]')

def audit(text):
    states = {}
    for line in text.splitlines():
        if line.startswith('ASYNC_ISSUE '):
            row = {k:int(v) for k,v in FIELDS.findall(line)}
            if row['cc'] in states: raise ValueError('Multiple engines/clocks: split by instance before auditing')
            states[row['cc']] = row
    reads = [tuple(map(int,m)) for m in READ.findall(text)]
    if not states or not reads: raise ValueError('Missing issue states or successful requests')
    issued = {r[0]:r for r in reads}
    if len(issued)!=len(reads): raise ValueError('More than one read per physical port per clock')
    begin,end=min(states),max(issued)
    current=None; bins=collections.Counter(); intervals=[]
    for cc in range(begin,end+1):
        current=states.get(cc,current)
        if current is None: raise ValueError('No state for request clock')
        if cc in issued:
            if not current['active'] or not current['permitted']:
                raise ValueError(f'Read without active descriptor and matching grant at {cc}')
            if current['file']!=issued[cc][1]:raise ValueError(f'Read uses wrong file at {cc}')
            reason='issued'
        elif not current['active']: reason='no_unissued_request'
        elif not current['metadata']: reason='metadata_unavailable'
        elif current.get('walking')==0: reason='waiting_for_trigger_or_block_start'
        elif current.get('storage_space')==0: reason='no_reserved_pmu_capacity_available'
        elif not current['pre_request_ready']: reason='frontend_not_ready_not_proof_of_full_pmu'
        elif not current['permitted']: reason='no_matching_read_credit'
        else: reason='unexplained_ready_permitted_gap'
        bins[reason]+=1
        if intervals and intervals[-1]['reason']==reason and intervals[-1]['end']==cc-1:intervals[-1]['end']=cc
        else:intervals.append(dict(begin=cc,end=cc,reason=reason))
    return dict(scope='One request engine from first diagnostic through final issued read; excludes response/store retirement and final output End',
                begin=begin,end=end,cycles=end-begin+1,reads=len(reads),counts=dict(bins),intervals=intervals,
                four_state_pmu_proof=False)

def main():
    p=argparse.ArgumentParser();p.add_argument('log',type=Path);p.add_argument('--output',type=Path,required=True);a=p.parse_args()
    data=a.log.read_bytes();out=audit(data.decode());out['log_sha256']=hashlib.sha256(data).hexdigest()
    a.output.write_text(json.dumps(out,indent=2)+'\n');print(json.dumps(out['counts']))
    return 2 if out['counts'].get('unexplained_ready_permitted_gap',0) else 0
if __name__=='__main__':raise SystemExit(main())

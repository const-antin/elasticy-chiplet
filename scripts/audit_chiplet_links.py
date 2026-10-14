"""Audit every native target, including adapters, stores and phase handoffs.

Counts are configured directed target entries, not distinct physical wires or
simultaneously live reservations. A target belongs to its source configuration's
context; cross-context handoffs are counted explicitly. Chiplet distance is
Manhattan endpoint distance, not a claim about the runtime packet route.
"""
import argparse,json,collections
from pathlib import Path

def audit(out, router_width=9,router_height=10):
    p=out/'hwsim'
    native=json.loads((p/'spatial-attention-routes.json').read_text())['native_configs']
    groups={g['group']:g for g in json.loads((p/'packing-final-details.json').read_text())}
    assert native and groups, 'empty native placement is not a completed layer'
    assert {int(k) for k in native} == set(groups), 'native mapping omits packed configurations'
    manifest=json.loads((out/'step/gpt_oss_layer_manifest.json').read_text())
    f=manifest['flashdecode']['phase_groups']
    names={0:'QKV preparation/projection',f['local']:'Local attention',f['normalize']:'Attention normalization',f['normalize']+1:'Output projection/router',20:'Expert FFN/mixture',21:'Residual/output'}
    names.update({c:f'Attention merge {i+1}' for i,c in enumerate(f['merge_levels'])})
    if any(g['context']==1 for g in groups.values()):names[1]='Query assembly'
    counts=collections.defaultdict(collections.Counter);edges=[]
    for source,n in native.items():
        source=int(source);sc=[n['router'][0]//router_width,n['router'][1]//router_height]
        for t in n['targets']:
            target=t['group'];assert target in groups, 'native target has no packed configuration'
            d=native[str(target)];dc=[d['router'][0]//router_width,d['router'][1]//router_height]
            distance=sum(abs(a-b) for a,b in zip(sc,dc));ctx=groups[source]['context'];tc=groups[target]['context']
            category='local' if distance==0 else 'neighbor' if distance==1 else 'wide'
            counts[ctx][category]+=1;counts[ctx]['total']+=1
            if ctx!=tc:counts[ctx]['phase_handoffs']+=1
            edges.append(dict(source=source,destination=target,target_port=t['port'],source_context=ctx,destination_context=tc,source_chip=sc,destination_chip=dc,distance=distance,category=category))
    assert edges, 'native mapping contains no connections'
    assert set(counts)<=set(names), 'source context missing from phase manifest'
    phases=[dict(context=c,name=names.get(c,str(c)),**{k:counts[c][k] for k in ('total','local','neighbor','wide','phase_handoffs')},cross_chiplet=counts[c]['neighbor']+counts[c]['wide']) for c in sorted(counts)]
    return dict(out=str(out),definition=__doc__,per_phase=phases,totals={k:sum(r[k] for r in phases) for k in ('total','local','neighbor','wide','cross_chiplet','phase_handoffs')},all_cross_chiplet_neighbors=all(e['distance']<=1 for e in edges),edges=edges)

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--out',type=Path,required=True);p.add_argument('--output',type=Path,required=True);p.add_argument('--require-neighbors',action='store_true');a=p.parse_args()
    r=audit(a.out);a.output.write_text(json.dumps(r,indent=2)+'\n')
    for phase in r['per_phase']:print(phase)
    print('Totals:',r['totals'])
    if a.require_neighbors and not r['all_cross_chiplet_neighbors']:raise SystemExit('FAIL: native target entries still span multiple chiplet boundaries')

"""Compute sensitivity experiments; bandwidth changes are analytical probes only."""
import argparse, contextlib, json, os, sys
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT/'investigations/mamba-dit-semantics'))
from mamba_layer import make_inputs, build
from probe import serialize, step_perf, HBMConfig, SimConfig

def main():
    parser=argparse.ArgumentParser();parser.add_argument('--out',type=Path,required=True);parser.add_argument('--optimized',action='store_true')
    args=parser.parse_args();base=args.out.resolve();base.mkdir(parents=True,exist_ok=True)
    rows=[]
    for phase in [None,1,2,3,4,5,'all']:
        p,x=make_inputs(16,42)
        kw=dict(state_parallel=4,activation_parallel=4,delta_parallel=4,balanced_conv=True,defer_gating=True,precompute_update=True,gate_parallel=2) if args.optimized else dict(state_parallel=2)
        g=build(p,x,tensor_parallel=4,schedule='scan',state_diagnostics=False,**kw)
        changed=[]
        for n in g:
            if hasattr(n,'compute_bw') and (phase=='all' or n.group_id==phase):
                changed.append(dict(id=n.instance_id,phase=n.group_id,op=type(n).__name__,fn=type(getattr(n,'fn',None)).__name__,old_bw=n.compute_bw))
                n.compute_bw=1000000000
        out=base/str(phase);out.mkdir(exist_ok=True);previous=Path.cwd()
        try:
            os.chdir(out)
            with open('serialize.log','w') as f,contextlib.redirect_stdout(f):serialize(g,'graph.pb',True,phases=g.graph['phases'])
            result=step_perf.run_graph('graph.pb',False,HBMConfig(8192,48,1,1,256,1),SimConfig(2,True,False),None)
        finally:os.chdir(previous)
        rows.append(dict(unlimited_compute_phase=phase,result=list(result),changed=changed))
        (base/'profile.json').write_text(json.dumps(rows,indent=2)+'\n')
        print(phase,result,flush=True)
if __name__=='__main__':main()

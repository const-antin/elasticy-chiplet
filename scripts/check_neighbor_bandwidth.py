#!/usr/bin/env python3
"""Characterize the actual DAM bandwidth allocator with varying active ports."""
import argparse,hashlib,json,subprocess,tempfile
from pathlib import Path
p=argparse.ArgumentParser(description=__doc__);p.add_argument('--output',type=Path,required=True);a=p.parse_args()
root=Path(__file__).resolve().parents[1]
source=root/'elasticy/sim/dam/runtime/src/fabric_bandwidth.rs'
main=r'''
fn main() {
 for (credits,period) in [(1,1),(1,2),(1,4),(16,125)] {
  for active in [1usize,2,4,8,16,38] {
   let mut budget=Budget::new(38,credits,period,false);let mut count=0;
   let wants:Vec<bool>=(0..38).map(|p|p<active).collect();
   for _ in 0..=1000 {
    let used:Vec<bool>=(0..38).map(|p|p<active && budget.available(p)).collect();
    count+=used.iter().filter(|v|**v).count();budget.advance(&wants,&used);
   }
   println!("{credits},{period},{active},{count}");
  }
 }
}
'''
with tempfile.TemporaryDirectory(prefix='neighbor-bandwidth-') as d:
 d=Path(d);src=d/'probe.rs';src.write_text(source.read_text()+main)
 subprocess.run(['rustc','--edition=2021',str(src),'-o',str(d/'probe')],check=True)
 output=subprocess.check_output([str(d/'probe')],text=True)
rows=[]
for line in output.splitlines():
 c,p,active,count=map(int,line.split(','));expected=min(c,active*p)*(1000//p)
 assert count==expected,(c,p,active,count,expected)
 rows.append(dict(credits=c,period=p,active_ports=active,transfers=count,cycles=1000,nominal_tiles_per_cycle=c/p,achieved_tiles_per_cycle=count/1000))
result=dict(scope='Actual production allocator, saturated selected ports; not full-layer hardware timing.',source_sha256=hashlib.sha256(source.read_bytes()).hexdigest(),all_checks_passed=True,observations=rows,semantics='Shared per-side pool, capacity one refill batch; unused credits persist between refills. Round-robin grants divide sustained bandwidth among requesting ports. Held per-port permission is distinct from flow control.')
a.output.parent.mkdir(parents=True,exist_ok=True);a.output.write_text(json.dumps(result,indent=2)+'\n');print(f'Verified {len(rows)} allocator cases: {a.output}')

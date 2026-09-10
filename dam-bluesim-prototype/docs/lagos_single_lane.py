#!/usr/bin/env python3
"""Build a fully single-lane router and DAM mapping from the measured 1-bit snapshot."""
import difflib
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
from single_lane_transform import transform_router

root=Path.cwd(); original=root/'results/scalar1-n2-pzrgahc9'
session=Path(tempfile.mkdtemp(prefix='single-lane-n2-',dir=root/'results'))
print('EXPERIMENT '+str(session),flush=True)
for tree in ['src','res','bsc-contrib']:
    shutil.copytree(original/'elasticy'/tree,session/'elasticy'/tree)
proto=session/'dam-bluesim-prototype'
shutil.copytree(original/'dam-bluesim-prototype/chiplets',proto/'chiplets')
for name in ['Cargo.toml','Cargo.lock']:
    shutil.copy2(root/'dam-bluesim-prototype'/name,proto/name)
shutil.copytree(root/'dam-bluesim-prototype/src',proto/'src')
os.symlink(root/'dam-bluesim-prototype/dam',proto/'dam',target_is_directory=True)
# Separate build artifacts: the measured two-lane driver remains untouched.
shutil.copytree(root/'dam-bluesim-prototype/target',proto/'target')
changes=[]
def edit(path, fn):
    old=path.read_text(); new=fn(old); assert old!=new,path
    path.write_text(new)
    name=str(path.relative_to(session))
    changes.extend(difflib.unified_diff(old.splitlines(True),new.splitlines(True),fromfile='a/'+name,tofile='b/'+name))
def replace(path,old,new):
    assert old in path.read_text(),(path,old)
    edit(path,lambda s:s.replace(old,new))
edit(session/'elasticy/src/Interconnect/VCInterconnect.bsv',transform_router)
# Single-lane schedules fall below the old 500k-line trigger; retain baseline splitting.
replace(session/'elasticy/res/bsc_cxx_wrapper.sh', '"$LINES" -gt 500000', '"$LINES" -gt 0')
replace(session/'elasticy/res/split_schedule.py', 'MIN_LINES_TO_SPLIT = 500000', 'MIN_LINES_TO_SPLIT = 0')
# Obsolete aggregate two-flit type has no remaining users in this snapshot.
p=session/'elasticy/src/Interconnect/InterconnectTypes.bsv'
edit(p,lambda s:s[:s.index('// Wide flit:')])
p=session/'elasticy/src/System/MultiChipSystem.bsv'
edit(p,lambda s:'\n'.join(line for line in s.splitlines() if not re.search(r'\b(?:ab1|ba1|push_ab1|pop_ab1|push_ba1|pop_ba1)\b',line))+'\n')
p=proto/'chiplets/NodeWorker.bsv'
def node(s):
    s=s.replace('TMul#(8, TAdd#(HETERO_IC_WIDTH, HETERO_IC_HEIGHT))','TMul#(4, TAdd#(HETERO_IC_WIDTH, HETERO_IC_HEIGHT))')
    s=s.replace('Integer count = 8 * (w + h);','Integer count = 4 * (w + h);').replace('Integer credits = 4 * (w + h);','Integer credits = 2 * (w + h);')
    start=s.index('    for (Integer y=0; y<h; y=y+1) begin')
    stop=s.index('    // Read pre-cycle status',start)
    loops=''
    for axis,length,sides in [('y','h',[('left','y'),('right','h+y')]),('x','w',[('top','2*h+x'),('bottom','2*h+w+x')])]:
        loops+=f'    for (Integer {axis}=0; {axis}<{length}; {axis}={axis}+1) begin\n'
        for kind,base in [('data',''),('credit','credits+')]:
            for side,index in sides:
                idx=base+index
                loops+=f'        lanes[{idx}] <- mkNodeExternalLane({idx}, sys.{kind}_edge_{side}[{axis}].out_0, sys.{kind}_edge_{side}[{axis}].put_a, frame);\n'
        loops+='    end\n\n'
    return s[:start]+loops+s[stop:]
edit(p,node)
replace(proto/'chiplets/native/node_bridge.cpp','lanes = 8 * (width + height);','lanes = 4 * (width + height);')
replace(proto/'chiplets/build_node.py',"'lanes': 8*(width+height)","'lanes': 4*(width+height)")
replace(proto/'src/node_worker.rs','hello.lanes == 8 * (hello.width + hello.height)','hello.lanes == 4 * (hello.width + hello.height)')
p=proto/'src/fabric_mesh.rs'
def geometry(s):
    s=s.replace('lanes: 8 * (width + height)','lanes: 4 * (width + height)')
    s=re.sub(r'([24]) \* ((?:self|g)\.(?:height|width))',lambda m:('2 * ' if m[1]=='4' else '')+m[2],s)
    s=s.replace('.lanes, 88)', '.lanes, 44)').replace('for n in [1, 2, 3]', 'for n in [1, 2, 3, 4]')
    pos=s.rfind('}')
    s=s[:pos]+'''    #[test]
    fn single_lane_side_mapping_and_channel_count() {
        let g = Geometry::new(2, 8, 8).unwrap();
        assert_eq!(g.lanes, 44);
        assert_eq!(g.side_ports(), 6);
        assert_eq!(links(g, 8, 8).len(), 2464);
        assert_eq!(g.side_port(0), (3, 0));
        assert_eq!(g.side_port(6), (1, 0));
        assert_eq!(g.side_port(12), (0, 0));
        assert_eq!(g.side_port(17), (2, 0));
        assert_eq!(g.side_port(21), (2, 4));
    }
'''+s[pos:]
    return s
edit(p,geometry)
(session/'single-lane.patch').write_text(''.join(changes))
(session/'experiment.json').write_text(json.dumps(dict(baseline=str(original),scalar_bits=1,mesh_lanes=1,boundary_channels=44,router_input_fifos=20),indent=2))
print('PREPARED '+str(session),flush=True)
# Run independent compiler jobs concurrently; finish both before benchmarking.
logs=[(session/'build.log').open('w'),(session/'driver-build.log').open('w')]
env=dict(os.environ,CXX='clang++',CC='clang')
model_command=['python3',str(proto/'chiplets/build_node.py'),'--grid-n','2','--build-dir',str(session/'model'),'--opt-level','2','--jobs','72']
model=subprocess.Popen(model_command,env=env,stdout=logs[0],stderr=subprocess.STDOUT)
cargo=['/home/hossfeld/.cargo/bin/cargo','+1.88.0','test','--offline','--release','-j','72']
rc=subprocess.run(cargo,cwd=proto,stdout=logs[1],stderr=subprocess.STDOUT).returncode
if rc==0:
    rc=subprocess.run(cargo[:2]+['build','--offline','--release','-j','72'],cwd=proto,stdout=logs[1],stderr=subprocess.STDOUT).returncode
print('DRIVER EXIT '+str(rc),flush=True)
mc=model.wait(); print('MODEL EXIT '+str(mc),flush=True)
for f in logs:f.close()
assert rc==0 and mc==0,session
print('BUILD PASS '+str(session),flush=True)

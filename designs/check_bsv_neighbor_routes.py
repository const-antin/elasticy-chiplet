#!/usr/bin/env python3
"""Compile and run actual PMUTypes.routingDirection for all endpoint pairs."""
from pathlib import Path
import subprocess
import tempfile
from design import Design
from emit_bsv import emit
from generate import build
from neighbor_topology import topology

ROOT=Path(__file__).resolve().parents[1]

def check(design,node,local,n=4):
    # One chip routes BFS control over chip-wide coordinates, across seams.
    chip=local and design.mode == 'non-chiplet'
    grid=topology(design) if chip else topology(design,node); endpoints=grid.endpoints
    with tempfile.TemporaryDirectory(prefix='neighbor-routes-') as raw:
        out=Path(raw)
        if local: (out/'NodeLayout.bsv').write_text(emit(design,node))
        body=['package NeighborRouteTest;', 'import PMUTypes::*;', 'import Parameters::*;']
        for name,axis in [('ex',0),('ey',1)]:
            body += [f'function PMUCoord {name}(UInt#(16) e);', 'PMUCoord v=0;']
            body += [f'if (e=={i}) v={xy[axis]};' for i,xy in enumerate(endpoints)]
            body += ['return v;', 'endfunction']
        body += ['function Bool occupied(PMUCoord x, PMUCoord y);', 'Bool yes=False;']
        body += [f'if (x=={x} && y=={y}) yes=True;' for x,y in endpoints]
        body += ['return yes;', 'endfunction', '(* synthesize *)', 'module mkNeighborRouteTest(Empty);',
                 'Reg#(UInt#(16)) source <- mkReg(0);', 'Reg#(UInt#(16)) target <- mkReg(0);',
                 'Reg#(UInt#(16)) hops <- mkReg(0);', 'Reg#(PMUCoord) x <- mkReg(0);',
                 'Reg#(PMUCoord) y <- mkReg(0);', 'Reg#(Bool) begin_pair <- mkReg(True);',
                 'rule init_pair(begin_pair); x<=ex(source); y<=ey(source); hops<=0; begin_pair<=False; endrule',
                 'rule hop(!begin_pair);', 'let direction=routingDirection(x,y,ex(target),ey(target));',
                 'if (x==ex(target) && y==ey(target)) begin',
                 'if (isValid(direction)) $fatal(1,"nonempty self route");',
                 f'if (target=={len(endpoints)-1}) begin',
                 f'if (source=={len(endpoints)-1}) begin $display("PASS all {len(endpoints)**2} ordered endpoint routes"); $finish(0); end',
                 'else begin source<=source+1; target<=0; end', 'end else target<=target+1;',
                 'begin_pair<=True;', 'end else begin',
                 f'if (hops>={len(endpoints)} || !isValid(direction)) $fatal(1,"route failed");',
                 'PMUCoord nx=x; PMUCoord ny=y;', 'case (fromMaybe(DIR_N,direction))',
                 'DIR_N: ny=y+1; DIR_S: ny=y-1; DIR_W: nx=x-1; DIR_E: nx=x+1;', 'endcase',
                 'if (!occupied(nx,ny)) $fatal(1,"route enters a hole: %0d,%0d -> %0d,%0d",x,y,nx,ny);',
                 'x<=nx; y<=ny; hops<=hops+1;', 'end', 'endrule', 'endmodule', 'endpackage']
        source=out/'NeighborRouteTest.bsv'; source.write_text('\n'.join(body)+'\n')
        paths=['+',str(out)]+[str(p) for p in (ROOT/'elasticy/src').rglob('*') if p.is_dir()]+[str(ROOT/'elasticy/src')]
        common=['bsc','-sim','-cpp','-D','SIM_SCALAR_BITS=1','-p',':'.join(paths),'-bdir',str(out),'-simdir',str(out),'-info-dir',str(out)]
        if local: common+=['-D','NODE_LAYOUT']
        else: common+=['-D','CHIPLET_SYSTEM','-D',f'CHIPLET_GRID_N={n}']
        with (out/'build.log').open('w') as log:
            for cmd in [common+['-u','-g','mkNeighborRouteTest',str(source)],common+['-e','mkNeighborRouteTest','-o',str(out/'sim')]]:
                result=subprocess.run(cmd,cwd=ROOT,stdout=log,stderr=subprocess.STDOUT)
                if result.returncode:
                    log.flush(); raise RuntimeError((out/'build.log').read_text())
        result=subprocess.run([str(out/'sim')],cwd=ROOT,text=True,capture_output=True,check=True)
        print(('NODE_LAYOUT '+node.class_key() if local else f'GRID_N{n}')+': '+result.stdout.strip())

if __name__=='__main__':
    design=build('non-chiplet',1,4,4)
    for nodes in design.node_classes().values(): check(design,nodes[0],True)
    for n in (1,4):
        design=build('chiplet',n,1,1); check(design,design.nodes()[0],False,n)

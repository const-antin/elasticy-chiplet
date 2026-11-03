#!/usr/bin/env python3
"""Allocate actual generated IO read extents, including padding and expert indices.
Reject unknown address walks rather than inventing an allocation. No trace-based
sizing: runtime indices remain legal throughout the declared expert range.
"""
import argparse,ast,json,re,hashlib
from pathlib import Path

def integer(expr,bits):
    expr=expr.replace('valueOf(SizeOf#(Scalar))',str(bits)).replace('fromInteger','').strip()
    def ev(n):
        if isinstance(n,ast.Constant) and type(n.value)==int:return n.value
        if isinstance(n,ast.UnaryOp) and isinstance(n.op,ast.USub):return -ev(n.operand)
        if isinstance(n,ast.BinOp):
            x,y=ev(n.left),ev(n.right)
            if isinstance(n.op,ast.Add):return x+y
            if isinstance(n.op,ast.Sub):return x-y
            if isinstance(n.op,ast.Mult):return x*y
            if isinstance(n.op,(ast.Div,ast.FloorDiv)):return x//y
        raise ValueError('unsupported address expression '+expr)
    v=ev(ast.parse(expr,mode='eval').body)
    if v<0:raise ValueError('negative address extent')
    return v

def cons(text,bits):
    out=[];pos=text.index('Cons(')
    while text[pos:].startswith('Cons('):
        start=pos+5;depth=0;i=start
        while i<len(text):
            c=text[i]
            if c=='(':depth+=1
            elif c==')':depth-=1
            elif c==',' and depth==0:break
            i+=1
        out.append(integer(text[start:i],bits));pos=i+1
        while text[pos].isspace():pos+=1
    if not text[pos:].startswith('Nil') or len(out)!=8:raise ValueError('unsupported vector')
    return out

def emit(packed,routes,manifest,data_dir,bits,width,height,grid):
    sources={p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in (packed,routes,manifest)}
    cfgs=json.loads(routes.read_text())['native_configs'];manifest_data=json.loads(manifest.read_text());streams={s['node_id']:s for s in manifest_data['streams']}
    regions={};group=None
    for line in packed.read_text().splitlines():
        m=re.search(r'\bconfig_(\d+)\s*=',line)
        if m:group=m[1]
        if 'Tag_AddressStream' not in line or 'direction: tagged Read' not in line:continue
        if group not in cfgs:raise ValueError('reader has no physical group')
        x,y=cfgs[group]['router'];chip=y//height*grid+x//width
        fid=int(re.search(r'file_path_id: (\d+)',line)[1]);meta='scalar_metadata: True' in line
        shape=cons(re.search(r'shape: (.*?), stride:',line)[1],bits)
        strides=cons(re.search(r'stride: (.*?), base:',line)[1],bits)
        base=integer(re.search(r'base: (.*?), bits_per_beat:',line)[1],bits)
        beat=integer(re.search(r'bits_per_beat: (.*?), transposed:',line)[1],bits)
        high=base+sum(max(d-1,0)*s for d,s in zip(shape,strides))+(beat+7)//8
        start=re.search(r'start: (.*?), shape:',line)[1]
        if start.startswith('tagged IndexedPulse'):
            experts=streams[fid].get('full_expert_count')
            if streams[fid]['name'].startswith('routing.expert_lookup.'):
                experts=manifest_data['config']['num_experts']
            if not experts:raise ValueError(f'{fid}: runtime index has no declared range')
            scale=integer(re.search(r'scale: (.*?), trigger_rank:',start)[1],bits)
            high+=(experts-1)*scale
        elif not (start.startswith('tagged Self') or start.startswith('tagged Pulse')):
            raise ValueError(f'{fid}: unsupported runtime address walk {start}')
        size=high if meta else high*(16//bits)
        size=(size+4095)//4096*4096
        key=(chip,fid)
        if key in regions:
            if regions[key]['metadata']!=meta:raise ValueError('inconsistent datatype')
            regions[key]['size']=max(size,regions[key]['size'])
        else:regions[key]=dict(chiplet=chip,file_id=fid,size=size,simulation_scalar_bits=bits,metadata=meta,synthetic=not meta,path=str((data_dir/f'{fid}.hex').resolve()))
    cursors={}
    for (chip,fid),r in sorted(regions.items()):
        r['base']=cursors.get(chip,0);cursors[chip]=r['base']+r['size']
        if cursors[chip]>16*1024**3:raise ValueError(f'chiplet {chip} exceeds 16 GiB')
    return dict(schema=1,sources=sources,scope='IO reads only; BF16 tensor traffic, real scalar metadata; synthetic tensor payload',allocated_bytes=cursors,regions=list(regions.values()))
if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--packed',type=Path,required=True);p.add_argument('--routes',type=Path,required=True);p.add_argument('--manifest',type=Path,required=True);p.add_argument('--data-dir',type=Path,required=True);p.add_argument('--out',type=Path,required=True);p.add_argument('--scalar-bits',type=int,choices=(1,4),default=1);p.add_argument('--chiplet-width',type=int,required=True);p.add_argument('--chiplet-height',type=int,required=True);p.add_argument('--grid',type=int,default=8);a=p.parse_args()
    result=emit(a.packed,a.routes,a.manifest,a.data_dir,a.scalar_bits,a.chiplet_width,a.chiplet_height,a.grid)
    a.out.write_text(json.dumps(result,indent=2)+'\n');print('allocated',len(result['regions']),'regions; max bytes/chiplet',max(result['allocated_bytes'].values()))

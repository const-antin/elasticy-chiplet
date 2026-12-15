#!/usr/bin/env python3
"""Run a pre-pack graph using separately compiled BSV operators and DAM FIFOs."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import resource
import shutil
import subprocess
import sys
import time
import uuid
from build import ROOT, build_operator, tool
from configurations import encode_graph
from wrappers import SPECS


def positive(value):
    n=int(value)
    if n<1: raise argparse.ArgumentTypeError('must be positive')
    return n


def check_process_capacity(count):
    """Reject graphs that cannot fit even on an otherwise idle host.

    Each node needs its own persistent Bluesim process. This is only a lower
    bound check: other processes and memory can reduce actual capacity further.
    """
    limit, _ = resource.getrlimit(resource.RLIMIT_NPROC)
    if limit != resource.RLIM_INFINITY and count + 1 > limit:
        raise ValueError(
            f'{count} operators require {count} persistent Bluesim processes '
            f'plus the DAM coordinator, exceeding the per-user process limit '
            f'of {limit}; this backend cannot run this graph on this host')


def prepare_data(graph, origin, destination, scalar_bits, mock_tensor_io=False):
    """Isolate outputs; prefer explicit hardware hex, otherwise quantize tensor sidecars.

    Tensor values are truncated to signed simulation-width integers, packed
    row-major within each physical tile (first scalar in the low bits).
    This is reduced-width hardware data, not a floating-point golden model.
    """
    destination.mkdir()
    writers={f["id"] for f in graph.get("files",[]) if f["write"]}
    readers={f["id"] for f in graph.get("files",[]) if not f["write"]}
    if writers & readers: raise ValueError(f"files used for both input and output: {sorted(writers & readers)}")
    seen={}
    conversions=[]
    mocked=[]
    for f in graph.get('files',[]):
        fid=f['id']; target=destination/f'{fid}.hex'
        if f['write']:
            if fid in seen: raise ValueError(f'file {fid} is both input and output; unsupported')
            continue
        signature=(tuple(f.get('tile_shape',[])),f.get('metadata',False),tuple(f.get('tensor_grid') or []))
        if fid in seen:
            if seen[fid]!=signature: raise ValueError(f'file {fid} has incompatible reader geometries')
            continue
        seen[fid]=signature
        if mock_tensor_io and not f.get('metadata',False):
            mocked.append(fid)
            continue
        image=origin/f'{fid}.hex'
        if image.is_file():
            shutil.copy2(image,target); continue
        import numpy as np
        choices=[origin/f'{prefix}_{fid}.npy' for prefix in ('LinearOffChipLoad','RandomOffChipLoad','SelectGen','MetadataGen')]
        existing=[p for p in choices if p.is_file()]
        if len(existing)!=1: raise ValueError(f'need an unambiguous real input image or tensor for file {fid} under {origin}')
        src=existing[0]; data=np.load(src,allow_pickle=False)
        if src.name.startswith('MetadataGen'):
            values=(f'{int(v)&0xffffffff:08x}' for v in data.ravel())
        elif src.name.startswith('SelectGen'):
            values=(f'{sum((1<<i) for i,b in enumerate(row) if b):032x}' for row in data.reshape(-1,data.shape[-1]))
        else:
            # Attention masks legitimately contain -infinity. The existing
            # reduced-width signed integer simulation format has no infinity;
            # encode its signed extremum and record that conversion explicitly.
            if np.issubdtype(data.dtype, np.floating):
                if np.isnan(data).any():
                    raise ValueError(f'{src}: NaN cannot be encoded as a hardware scalar')
                positive=int(np.isposinf(data).sum()); negative=int(np.isneginf(data).sum())
                if positive or negative:
                    data=np.nan_to_num(data, posinf=(1<<(scalar_bits-1))-1, neginf=-(1<<(scalar_bits-1)))
                    conversions.append(dict(file_id=fid,positive_infinity=positive,negative_infinity=negative))
            rows,cols=f['tile_shape']
            grid=f.get('tensor_grid')
            if not grid or len(grid)!=data.ndim+2 or any(n<1 for n in grid):
                raise ValueError(f'{src}: need a static tensor grid with two physical tile axes, got {grid}')
            logical_grid=grid[:-2]
            if tuple(data.shape[:-2])!=tuple(logical_grid[:-2]) or any(data.shape[-2+i]%logical_grid[-2+i] for i in range(2)):
                raise ValueError(f'{src}: tensor {data.shape} incompatible with grid {grid}')
            lr,lc=(data.shape[-2+i]//logical_grid[-2+i] for i in range(2))
            sr,sc=grid[-2:]
            exp_sr,exp_sc=(lr+rows-1)//rows,(lc+cols-1)//cols
            if (sr,sc)==(exp_sc,exp_sr):
                sr,sc=exp_sr,exp_sc
            elif (sr,sc)!=(exp_sr,exp_sc):
                raise ValueError(f'{src}: logical tile {lr}x{lc} incompatible with physical grid {grid}')
            # Preserve logical tiles, including padding when they are smaller
            # than the physical tile. Each logical tile owns its physical tile grid.
            logical=data.reshape(*data.shape[:-2],logical_grid[-2],lr,logical_grid[-1],lc)
            logical=logical.swapaxes(-3,-2).reshape(-1,lr,lc)
            padded=np.zeros((len(logical),sr*rows,sc*cols),dtype=data.dtype)
            padded[:,:lr,:lc]=logical
            tiled=padded.reshape(-1,sr,rows,sc,cols).swapaxes(-3,-2).reshape(-1,rows*cols)
            mask=(1<<scalar_bits)-1; width=(rows*cols*scalar_bits+3)//4
            values=(f'{sum((int(v)&mask)<<(scalar_bits*i) for i,v in enumerate(tile)):0{width}x}' for tile in tiled)
        target.write_text('\n'.join(values)+'\n')
    (destination/'input-conversion.json').write_text(json.dumps(dict(
        scalar_bits=scalar_bits,infinity_policy='signed extrema; control/timing only',
        converted_files=conversions,mocked_tensor_files=mocked),indent=2)+'\n')


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('graph',type=Path)
    p.add_argument('--data-dir',required=True,type=Path)
    p.add_argument('--depth',type=positive,default=os.getenv('HWSIM_DF_CHANNEL_CAPACITY','20'))
    p.add_argument('--latency',type=positive,default=os.getenv('HWSIM_OPERATOR_LATENCY','1'))
    p.add_argument('--scalar-bits',type=int,choices=[1,4],default=int(os.getenv('HWSIM_OPERATOR_SCALAR_BITS','4')))
    p.add_argument('--pmu-sets',type=positive,default=int(os.getenv('HWSIM_OPERATOR_PMU_SETS','128')))
    p.add_argument('--max-cycles',type=positive,default=int(os.getenv('HWSIM_OPERATOR_MAX_CYCLES','1000000')))
    p.add_argument('--warmup-cycles',type=int,default=int(os.getenv('HWSIM_OPERATOR_WARMUP_CYCLES','2000')),
                   help='clock configured hardware with graph traffic held before timing execution')
    p.add_argument('--timeout-secs',type=int,default=int(os.getenv('HWSIM_DF_SIM_TIMEOUT_SECS','600')))
    p.add_argument('--build-jobs',type=positive,default=os.getenv('HWSIM_OPERATOR_BUILD_JOBS',str(min(6,os.cpu_count() or 1))))
    p.add_argument('--runtime',type=Path)
    p.add_argument('--backend',choices=['native','process'],default=os.getenv('HWSIM_OPERATOR_BACKEND','native'))
    p.add_argument('--threads',type=positive,default=os.getenv('HWSIM_OPERATOR_THREADS','8'))
    p.add_argument('--trace',choices=['on','off'],default=os.getenv('HWSIM_OPERATOR_TRACE','on'))
    p.add_argument('--tensor-io',choices=['real','mock'],default=os.getenv('HWSIM_OPERATOR_TENSOR_IO','real'),
                   help='mock tensor reads/writes using the production BSV option; metadata stays real')
    a=p.parse_args()
    if a.timeout_secs<0:p.error('--timeout-secs must be nonnegative')
    if a.warmup_cycles<0:p.error('--warmup-cycles must be nonnegative')
    graph=json.loads(a.graph.read_text())
    if graph.get('schema_version')!=1:raise ValueError('unsupported operator graph schema')
    for n in graph['nodes']:
        if n['kind'] not in SPECS:raise ValueError(f'Unsupported node {n["id"]}: {n["kind"]}; no software fallback')
    if a.backend == 'process': check_process_capacity(len(graph['nodes']))
    # Parse and reject the entire graph before compiling anything expensive.
    encoded=encode_graph(a.graph.resolve().with_name('OperatorConfigs.bsv'),a.scalar_bits,a.pmu_sets,a.build_jobs)
    configs={int(parts[1]):[int(parts[2][max(0,len(parts[2])-8*(i+1)):len(parts[2])-8*i],16) for i in range(512)]
             for line in encoded.splitlines() if (parts:=line.split()) and parts[0]=='OPCONFIG'}
    if set(configs)!=set(range(len(graph['nodes']))):raise ValueError('configuration encoder omitted nodes')
    kinds=sorted({n['kind'] for n in graph['nodes']})
    with ThreadPoolExecutor(max_workers=a.build_jobs) as pool:
        paths=pool.map(lambda kind: str(build_operator(kind,a.scalar_bits,a.pmu_sets)),kinds)
        models=dict(zip(kinds,paths))
    if a.backend == 'native':
        from native_build import build_native
        # Several logical kinds share the same independently compiled core.
        with ThreadPoolExecutor(max_workers=a.build_jobs) as pool:
            unique=sorted(set(models.values()))
            native=dict(zip(unique,pool.map(build_native,unique)))
        models={kind:str(native[path]) for kind,path in models.items()}
        required=len(graph.get('files',[]))+64
        soft,hard=resource.getrlimit(resource.RLIMIT_NOFILE)
        if soft<required:
            resource.setrlimit(resource.RLIMIT_NOFILE,(required if hard==resource.RLIM_INFINITY else min(required,hard),hard))
        if resource.getrlimit(resource.RLIMIT_NOFILE)[0]<required:
            raise ValueError(f'native graph requires room for {required} open files')
    target_dir=Path(os.environ['CARGO_TARGET_DIR']).resolve() if os.environ.get('CARGO_TARGET_DIR') else ROOT/'runtime/target'
    runtime=a.runtime.resolve() if a.runtime else target_dir/'release/elasticy-operators'
    if not a.runtime:
        dam_dep = ROOT.parent / 'dam/deps/dam/Cargo.toml'
        if not dam_dep.exists():
            subprocess.run([sys.executable, str(ROOT.parent / 'dam/setup_dam.py')], check=True)
        subprocess.run(['cargo','build','--locked','--release','--manifest-path',str(ROOT/'runtime/Cargo.toml')],check=True)
    directory=a.graph.resolve().parent/'runs'/f'{time.strftime("%Y%m%d-%H%M%S")}-{uuid.uuid4().hex[:8]}'
    directory.mkdir(parents=True)
    data=directory/'data';prepare_data(graph,a.data_dir.resolve(),data,a.scalar_bits,a.tensor_io=='mock')
    interpreter=tool('bluetcl')
    library=Path(subprocess.check_output([interpreter],input='puts $env(BLUESPECDIR)\n',text=True).strip())
    config=dict(nodes=[dict(n,model=models[n['kind']],config=configs[i]) for i,n in enumerate(graph['nodes'])],
        links=graph['links'],data_dir=str(data),run_dir=str(directory),depth=a.depth,latency=a.latency,
        bluesim=dict(interpreter=interpreter,script=str(library/'tcllib/bluespec/bluesim.tcl')),
        max_cycles=a.max_cycles,timeout_secs=a.timeout_secs,warmup_cycles=a.warmup_cycles)
    config.update(native=a.backend=='native',threads=a.threads,trace=a.trace=='on',mock_tensor_io=a.tensor_io=='mock')
    if a.backend == 'native':
        from native_build import localize_files
        config['nodes']=localize_files(config['nodes'],data,a.scalar_bits,a.pmu_sets)
        metadata={f['id']:f.get('metadata',False) for f in graph.get('files',[])}
        for node in config['nodes']:
            if 'original_file_id' in node:
                node['metadata_io']=metadata[node['original_file_id']]
    config_path=directory/'runtime.json';config_path.write_text(json.dumps(config,indent=2)+'\n')
    (a.graph.resolve().parent/'latest-run.txt').write_text(str(directory)+'\n')
    print(f'Hardware-only dfsim: {len(graph["nodes"])} independent operators, FIFO depth {a.depth}, latency {a.latency}; {directory}',flush=True)
    subprocess.run([str(runtime),str(config_path)],check=True)


if __name__=='__main__':
    try:main()
    except (ValueError,RuntimeError,subprocess.CalledProcessError) as e:
        print(f'Hardware dfsim failed: {e}',file=sys.stderr);sys.exit(1)

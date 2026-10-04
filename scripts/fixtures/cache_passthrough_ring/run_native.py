#!/usr/bin/env python3
"""Portable reproduction of the exact historical CachePMU ring test.

This compiles the archived real cache hierarchy. It does not claim native
qualification of the separately ported main patch. No build occurs on import.
"""
import argparse
import collections
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import time

HERE=Path(__file__).resolve().parent
TOP='mkCachePassthroughRingHarness'
FLAGS=['+RTS','-K3G','-RTS','-sim','-cpp','-aggressive-conditions','-promote-warnings','G0021',
       '-steps','400000000','-steps-max-intervals','80','-Xcpp','-Wno-invalid-pp-token']
MACROS=['SIM_SCALAR_BITS=4','HYBRID_VC','CHIPLET_SYSTEM','CHIPLET_GRID_N=1','CHIPLET_GRID_X=4',
        'CHIPLET_GRID_Y=4','NODE_LAYOUT','CACHE_CHIP_HEIGHT=10','CACHE_CHIP_WIDTH=9','CACHE_CHIP_NUM_PMU=96',
        'CACHE_PMUS_PER_NODE=6','OFFCHIP_EXTERNAL_POOL','HYBRID_SYSTEM_SOURCE_SLOTS=20','DAM_CONFIG_BITS=8192',
        'DAM_RUNTIME_KNOBS','USE_CACHE_MEMORY','CACHE_NO_FETCH_WA','CACHE_CHIP_ENDPOINTS=1',
        'CACHE_L1_TILES=1024','CACHE_L2_TILES=512']

def require(ok,message):
    if not ok:raise ValueError(message)

def sha(path):return hashlib.sha256(Path(path).read_bytes()).hexdigest()

def save(path,value):
    path=Path(path);temporary=path.with_suffix('.tmp')
    temporary.write_text(json.dumps(value,indent=2)+'\n');temporary.replace(path)

def load(path,name):
    spec=importlib.util.spec_from_file_location(name,path);module=importlib.util.module_from_spec(spec)
    sys.modules[name]=module;spec.loader.exec_module(module);return module

def verify(files):
    for name,digest in files.items():require(Path(name).is_file() and sha(name)==digest,'Source/tool changed: '+name)

def select_tool(name):
    found=shutil.which(name)
    require(found is not None,'Required native tool missing: '+name)
    # Preserve clang++ symlink spelling: resolving it can select the C driver.
    return Path(os.path.abspath(found))

def environment(environ,bsc,cxx):
    excluded={'BLUESPECDIR','BLUESPEC_LD_LIBRARY_PATH','LD_LIBRARY_PATH','DYLD_LIBRARY_PATH'}
    clean={key:value for key,value in environ.items()
           if not key.startswith(('CACHE_','DAM_','HWSIM_','ELASTICY_')) and key not in excluded}
    return dict(clean,PATH=str(bsc.parent)+os.pathsep+clean.get('PATH',''),CXX=str(cxx),
                BLUESPECDIR=str((bsc.parent.parent/'lib').resolve()),OMP_NUM_THREADS='1',MKL_NUM_THREADS='1')

def verify_assets(assets):
    manifest=assets/'source-manifest.json';proof=json.loads(manifest.read_text())
    require(proof.get('schema_version')==1 and proof.get('required_checks')==7 and proof.get('period')==32768,
            'Historical asset manifest schema differs')
    files={}
    for name,row in proof['files'].items():
        require(not Path(name).is_absolute() and '..' not in Path(name).parts,'Unsafe historical asset path')
        path=assets/name
        require(path.is_file() and sha(path)==row['sha256'] and path.stat().st_size==row['bytes'] and
                path.stat().st_mode&0o777==row['mode'],'Historical asset changed: '+name)
        files[str(path)]=row['sha256']
    require(sha(assets/'CachePMU.original.bsv')==proof['original_sha256'] and
            sha(assets/'CachePMU.fixed-tested.bsv')==proof['fixed_tested_sha256'],'Historical asset source identity differs')
    files[str(manifest)]=sha(manifest)
    return files

def extract_source(assets,out):
    proof=json.loads((assets/'historical-source.json').read_text())
    archive=assets/'historical-source.tar.gz'
    require(sha(archive)==proof['archive_sha256'],'Historical archive changed')
    with tarfile.open(archive,'r:gz') as tar:
        members=tar.getmembers();names=[member.name for member in members]
        require(len(names)==len(set(names)) and set(names)==set(proof['files']),'Archive inventory differs')
        require(all(member.isfile() and not Path(member.name).is_absolute() and
                    '..' not in Path(member.name).parts for member in members),'Unsafe historical archive')
        for member in members:
            path=out/member.name;path.parent.mkdir(parents=True,exist_ok=True)
            path.write_bytes(tar.extractfile(member).read())
    files={str(out/name):row['sha256'] for name,row in proof['files'].items()}
    verify(files)
    require(all((out/name).stat().st_size==row['bytes'] for name,row in proof['files'].items()),'Archive byte counts differ')
    return files

def pid_start(pid):
    try:return (Path('/proc')/str(pid)/'stat').read_text().rsplit(')',1)[1].split()[19]
    except (OSError,IndexError):return None

def retained_wait(process,path):
    # Wall time alone never terminates a native run. Observe and keep ownership.
    warnings=[]
    while True:
        try:return process.wait(timeout=30),warnings
        except subprocess.TimeoutExpired:pass
        except Exception as error:warnings.append(repr(error))
        try:save(path,dict(status='RUNNING',pid=process.pid,start=pid_start(process.pid),warnings=warnings))
        except Exception as error:warnings.append('checkpoint: '+repr(error))
        time.sleep(1)

def invoke(command,cwd,env,log,files,admission=None):
    verify(files);child=None;launch_error=None;code=None
    launch=dict(command=list(map(str,command)),cwd=str(cwd),environment=env,source_before=files)
    with log.open('w') as stream:
        def spawn():
            nonlocal child
            verify(files)
            child=subprocess.Popen(command,cwd=cwd,env=env,stdout=stream,stderr=subprocess.STDOUT,start_new_session=True)
            launch.update(pid=child.pid,start=pid_start(child.pid),launched_unix=time.time())
            return child
        try:
            if admission:admission.launch(spawn,owner='portable-cache-ring')
            else:spawn()
            save(log.with_suffix('.launch.json'),launch)
        except BaseException as error:launch_error=error
        finally:
            if child is not None:
                code,observations=retained_wait(child,log.with_suffix('.progress.json'))
                # Actual wait return is durable before source guards or classifiers.
                save(log.with_suffix('.attempt.json'),dict(launch,observed_return_code=code,
                     log_sha256=sha(log),observation_errors=observations,launch_error=repr(launch_error) if launch_error else None))
    if launch_error:raise launch_error
    require(type(code) is int,'Actual native exit unknown')
    verify(files)
    return code

def verify_warnings(text,original):
    expected=collections.Counter(row for row in original.splitlines() if 'Warning:' in row)
    actual=collections.Counter(row for row in text.splitlines() if 'Warning:' in row)
    pattern=r"Warning: RegFile 'top\.l2_banks_[0-3]_(?:tags|ranks)_[0-3]' -- Read address is out of bounds: 0x0000003f"
    require(sum(expected.values())==48 and all(re.fullmatch(pattern,row) for row in expected),'Startup warnings differ')
    require(actual==expected,'Additional or changed native warnings')
    # These exact one-endpoint test warnings must precede runtime initialization.
    lines=text.splitlines()
    require(len(lines)>48 and all('Warning:' in row for row in lines[:48]) and
            not any('Warning:' in row for row in lines[48:]),'Warnings outside startup prefix')

def run(out,bsc,cxx,admission=None):
    require(not out.exists(),'Output directory already exists; failed attempts must be preserved')
    out.mkdir(parents=True);assets=HERE
    inputs=verify_assets(assets)
    env=environment(os.environ,bsc,cxx)
    source=out/'source';files=extract_source(assets,source)
    files.update(inputs);files.update({str(bsc):sha(bsc),str(cxx):sha(cxx)})
    checks=load(assets/'ring_checks.py','cache_ring_portable_checks')
    tools={}
    for name,tool in [('bsc',bsc),('cxx',cxx)]:
        result=subprocess.run([str(tool),'--version' if name=='cxx' else '-v'],env=env,capture_output=True,text=True)
        tools[name]=dict(path=str(tool),sha256=sha(tool),return_code=result.returncode,version=result.stdout+result.stderr)
    save(out/'tools.json',tools)
    directories=sorted({str(path.parent) for path in source.rglob('*.bsv')})
    builds={}
    for family,body in [('original','CachePMU.original.bsv'),('fixed','CachePMU.fixed-tested.bsv')]:
        directory=out/family;override=directory/'override';override.mkdir(parents=True)
        (override/'CachePMU.bsv').write_bytes((assets/body).read_bytes())
        (directory/'NodeLayout.bsv').write_bytes((assets/'NodeLayout.bsv').read_bytes())
        binding=dict(files);binding[str(override/'CachePMU.bsv')]=sha(override/'CachePMU.bsv')
        binding[str(directory/'NodeLayout.bsv')]=sha(directory/'NodeLayout.bsv')
        common=FLAGS+[word for macro in MACROS for word in ('-D',macro)]+[
            '-p','+:'+str(override)+':'+str(directory)+':'+str(assets)+':'+':'.join(directories),
            '-bdir',str(directory),'-simdir',str(directory),'-info-dir',str(directory)]
        commands=[[str(bsc),*common,'-u','-g',TOP,str(assets/'CachePassthroughRingHarness.bsv')],
                  [str(cxx),'-fPIC','-c',str(assets/'ring_stimulus.cpp'),'-o',str(directory/'stimulus.o')],
                  [str(bsc),*common,'-parallel-sim-link','2','-e',TOP,'-o',str(directory/'test'),'-Xc++','-O0',str(directory/'stimulus.o')]]
        for index,command in enumerate(commands):
            code=invoke(command,directory,env,directory/f'build-{index}.log',binding)
            require(code==0,'Native compiler failed; actual exit/log preserved')
        for name in ['test','test.so']:
            path=directory/name;require(path.is_file() and path.stat().st_size>0,'Native compiler output missing: '+name)
            binding[str(path)]=sha(path)
        builds[family]=dict(directory=directory,binding=binding)
    results=[];original=None
    for kind,mode in checks.CASES:
        family='original' if kind=='original-hints-on' else 'fixed';build=builds[family]
        log=out/f'{kind}-{mode}.log'
        native_env=dict(env,CACHE_RING_TEST_MODE=str(mode),CACHE_RING_HINTS='0' if kind.endswith('hints-off') else '1')
        code=invoke([str(build['directory']/'test')],build['directory'],native_env,log,build['binding'],admission)
        text=log.read_text()
        if original is None:original=text
        verify_warnings(text,original)
        result=checks.check_log(text,kind,mode,code)
        results.append(dict(kind=kind,mode=mode,observed_return_code=code,log_sha256=sha(log),**result))
        save(out/'native-results.json',results)
    checks.check_inventory(results);verify(files)
    save(out/'result.json',dict(status='PASS',scope='historical native reproduction; main-port native remains pending',
         source_before=files,source_after=files,tools=tools,flags=FLAGS,macros=MACROS,cases=results))

def main():
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--out',type=Path,required=True)
    parser.add_argument('--bsc',default='bsc');parser.add_argument('--cxx',default='clang++')
    parser.add_argument('--admission-helper',type=Path);parser.add_argument('--campaign-root',type=Path)
    args=parser.parse_args();admission=None
    if args.admission_helper:
        require(args.campaign_root is not None,'Shared campaign registry root required')
        admission=load(args.admission_helper.resolve(),'cache_ring_admission');admission.configure(args.campaign_root.resolve())
    run(args.out.resolve(),select_tool(args.bsc),select_tool(args.cxx),admission)

if __name__=='__main__':main()

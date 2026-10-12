#!/usr/bin/env python3
"""Build RTL regressions for bounded PMU token lookahead and stream retirement."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
from run_chiplet_overlap_hardware import checked

ROOT=Path(__file__).resolve().parents[1]

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--bsc',default=shutil.which('bsc'))
    p.add_argument('--output-dir',type=Path,default=ROOT/'examples/chiplet_overlap/out/token_lookahead_regular')
    p.add_argument('--depths',type=int,nargs='+',default=[64,2])
    p.add_argument('--skip-retirement',action='store_true')
    args=p.parse_args()
    if not args.bsc or not shutil.which('iverilog'): p.error('BSC and Icarus are required')
    if any(d<1 or d>128 for d in args.depths): p.error('test depths must be 1..128')
    out=args.output_dir.resolve(); out.mkdir(parents=True,exist_ok=True)
    env=dict(os.environ,LC_ALL='C')
    dirs=[]
    for name in ['src','test','bsc-contrib/Libraries','res']:
        base=ROOT/'elasticy'/name
        dirs += [base,*sorted(x for x in base.rglob('*') if x.is_dir())]
    reports=[]
    for depth in args.depths:
        build=out/f'depth-{depth}'; build.mkdir(exist_ok=True)
        common=[args.bsc,'-verilog','-bdir',build,'-vdir',build,'-info-dir',build]
        def compile(top,source):
            print(f'Compiling {top}, depth {depth}...',flush=True)
            source_path=ROOT/'elasticy/test'/source
            if source=='PMUPassthroughFeedbackTest.bsv':
                # Its only BDPI dependency is the process verdict. Preserve all
                # stimuli/assertions and use native RTL exits for Icarus.
                text=source_path.read_text()
                verdict='if (passed) test_success(); else test_failure();'
                assert text.count(verdict)==1
                source_path=build/source
                source_path.write_text(text.replace('import TestBase::*;', '')
                    .replace(verdict, 'if (passed) $finish(0); else $fatal(1, "FAILED passthrough feedback");'))
            checked(common+['-u','-cpp','-aggressive-conditions','+RTS','-K256M','-RTS','-steps-max-intervals','100',
                '-p','+:'+':'.join(map(str,dirs)),
                '-D',f'PMU_TOKEN_LOOKAHEAD={depth}','-D','STORAGE_CAPACITY_TRACE',
                '-g',top,source_path],build/f'{top}-build.log',build,env)
            assert '(G0021)' not in (build/f'{top}-build.log').read_text(),'Never-firing rule'
            binary=build/top
            checked(common+['-e',top,'-vsim','iverilog','-o',binary],build/f'{top}-link.log',build,env)
            return binary
        if depth == args.depths[0]:
            binary=compile('mkPMUTokenDescriptorTest','PMUTokenDescriptorTest.bsv')
            log=build/'descriptor.log'
            checked([binary],log,build,env)
            match=re.search(r'DESCRIPTOR_PASS buckets=128 descriptor_bits=(\d+) channel_bits=(\d+)',log.read_text())
            assert match and not re.search(r'FAIL|FATAL|ERROR',log.read_text()),str(log)
            print(f'PASS compact descriptors: {match[1]} bits versus {match[2]} bits',flush=True)
            reports.append(dict(case='descriptor_roundtrip',bits=int(match[1]),channel_bits=int(match[2]),log=str(log)))
        binary=compile('mkPMUTokenLookaheadTest','PMUTokenLookaheadTest.bsv')
        for name,flags in [('saturation',[]),('storage_limit',['+capacity']),('queued_end',['+short'])]:
            log=build/f'{name}.log'
            checked([binary,*flags],log,build,env)
            text=log.read_text()
            assert not re.search(r'FAIL|FATAL|ERROR|timeout',text), str(log)
            matches=re.findall(r'LOOKAHEAD_PASS depth=(\d+) capacity=(\d+) count=(\d+) epochs=2 cycles=(\d+)',text)
            holds=re.findall(r'LOOKAHEAD_HOLD epoch=(\d+) depth=(\d+) accepted=(\d+) capacity=(\d+) short=(\d+)',text)
            assert len(matches)==1 and len(holds)==2,str(log)
            print(f'PASS depth={depth} {name}: {holds[0][2]} inputs accepted while tokens blocked, two epochs',flush=True)
            reports.append(dict(depth=depth,case=name,accepted_while_blocked=int(holds[0][2]),cycles=int(matches[0][3]),log=str(log)))
        if depth==64 and not args.skip_retirement:
            cases=[(top,'PMUTokenRetirementTest.bsv','PASS: token retirement') for top in
                   ['mkPMUTokenRetirementTest','mkPMUTokenRetirementBackpressureTest','mkPMUTokenRetirementRepeatTest']]
            cases += [('mkPMUPassthroughFeedbackWindowTest','PMUPassthroughFeedbackTest.bsv','PASSED')]
            for top,source,marker in cases:
                binary=compile(top,source)
                log=build/f'{top}.log'
                checked([binary],log,build,env)
                text=log.read_text()
                assert marker in text and not re.search(r'FAIL|FATAL|ERROR|timeout',text),str(log)
                print(f'PASS {top}',flush=True)
                reports.append(dict(depth=depth,case=top,log=str(log)))
    (out/'report.json').write_text(json.dumps(dict(model='elasticy RTL / Icarus, regular linked-storage BSV_PMU',cases=reports),indent=2)+'\n')
    print(f'PASS: all PMU token lookahead regressions. {out/"report.json"}',flush=True)

if __name__=='__main__': main()

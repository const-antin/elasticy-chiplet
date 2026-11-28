#!/usr/bin/env python3
"""Standalone four-lane Scan-PMU hardware regressions; no compiler checkout needed.

The checked-in BSV fixtures pin compiler-emitted configurations. Their m/l/O
streams test control/timing with four-bit synthetic payloads; the separate
16-bit Select test checks payload/framing. These are not numerical attention
or a production-mesh benchmark. Preserve all logs and build intermediates.
"""
import argparse
import os
from pathlib import Path
import shutil
import subprocess


def main():
    root=Path(__file__).resolve().parents[1]
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-root',type=Path,default=root/'build/scan-pmu-hardware')
    parser.add_argument('--run-timeout',type=int,default=1800,help='Wall seconds per simulation; cycle watchdogs remain in the fixtures')
    parser.add_argument('--bsc',default=os.environ.get('BSC') or shutil.which('bsc'))
    args=parser.parse_args()
    if not args.bsc:parser.error('Set BSC or put bsc on PATH')
    out=args.build_root.resolve();out.mkdir(parents=True,exist_ok=True)
    env=dict(os.environ,LC_ALL='C',LANG='C')
    def run(cmd,log,timeout=1800):
        with log.open('w') as stream:
            r=subprocess.run(cmd,cwd=out,env=env,stdout=stream,stderr=subprocess.STDOUT,timeout=timeout)
        if r.returncode:raise SystemExit(f'Failed ({r.returncode}): {log}')
        return log.read_text()
    dirs=sorted({str(p.parent) for base in [root/'src',root/'bsc-contrib'] for p in base.rglob('*.bsv')})
    for mod,bits,marker in [('AutonomousSelectTest',16,'PASS autonomous Select'),
                            ('ScanPMUPipelineTest',4,'PASS scan pipeline suite'),
                            ('ScanPMUExpandedPipelineTest',4,'PASS scan pipeline suite')]:
        build=out/f'bsv-{bits}';build.mkdir(exist_ok=True)
        common=[args.bsc,'+RTS','-K256M','-RTS','-sim','-aggressive-conditions','-steps-max-intervals','10',
                '-cpp','-Xcpp','-Wno-invalid-pp-token','-D',f'SIM_SCALAR_BITS={bits}',
                '-bdir',str(build),'-simdir',str(build),'-info-dir',str(build),'-p','+:'+':'.join(dirs)]
        log=run(common+['-u','-g','mk'+mod,str(root/f'test/scan-pmu/{mod}.bsv')],out/f'{mod}-compile.log')
        if 'can never fire' in log:raise SystemExit(f'Dead hardware rule: {mod}')
        run(common+['-e','mk'+mod,'-o',str(build/mod),'-Xc++','-O0'],out/f'{mod}-link.log')
        log=run([str(build/mod)],out/f'{mod}-run.log',timeout=args.run_timeout)
        if marker not in log or 'FAIL' in log or 'FATAL' in log:raise SystemExit(f'Runtime failure: {mod}')
        print(mod+': PASS',flush=True)
    run(common+['-u','-g','mkReconfigurablePMU_3META_COMPUTE',str(root/'src/SCU/Groups/Reconfigurable_PMU_3META_COMPUTE.bsv')],out/'production-group-compile.log')
    print('Production PMU group: elaborated',flush=True)


if __name__=='__main__':main()

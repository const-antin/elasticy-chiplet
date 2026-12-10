#!/usr/bin/env python3
"""Compile/run top-k and existing unary regressions; emit synthesizable RTL.
Requires bsc and a C++ compiler. Run from any directory; pass an output directory.
"""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
root = Path(__file__).resolve().parents[1] / 'hardware'
out = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else root / 'build/topk-validation'
paths = ':'.join(map(str, sorted({p.parent for p in (root/'src').rglob('*.bsv')} | {root/'test'})))+':+'
env = dict(os.environ, LC_ALL='C', LANG='C', GHCRTS='-K3G', CXX=str(root/'res/bsc_cxx_wrapper.sh'))
def run(args, expected=None):
    print('+', ' '.join(map(str,args)),flush=True)
    if expected is None:
        subprocess.run(list(map(str,args)),cwd=root,env=env,check=True)
    else:
        result=subprocess.run(list(map(str,args)),cwd=(root/"test/topk-mock" if expected=="TOPK_MOCK_PASS" else root),env=env,check=True,
                              stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=120)
        print(result.stdout,flush=True)
        assert expected in result.stdout, "Simulation exited without its success marker"
        if expected == "TOPK_MOCK_PASS":
            # Same first-result cycle for full BF16 and compact timing payloads.
            first = result.stdout.split('TOPK_MOCK_FIRST_MASK cycle=', 1)[1].splitlines()[0]
            assert first == '6', result.stdout
for scalar_bits in (16,4,1):
    build=out/f'bf{scalar_bits}'; build.mkdir(parents=True,exist_ok=True)
    common=['-p',paths,'-bdir',build,'-simdir',build,'-info-dir',build,'-D',f'SIM_SCALAR_BITS={scalar_bits}']
    for top in (('TopKMultihotTest','TopKPackTest','TopKMockTest','TopKRoutingTest','MetadataArithmeticTest') if scalar_bits==16 else ('TopKMockTest','MetadataArithmeticTest')):
        if os.environ.get('TOPK_SKIP_COMPLETED') and scalar_bits==16 and top in ('TopKMultihotTest','TopKPackTest'):
            continue
        run(['bsc','-u','-sim','-cpp','-Xcpp','-Wno-invalid-pp-token','-check-assert','-aggressive-conditions',*common,'-g','mk'+top,root/'test'/f'{top}.bsv'])
        run(['bsc','-sim','-e','mk'+top,*common,'-Xc++','-O0','-o',build/top])
        run([build/top], "TOPK_MULTIHOT_PASS" if top == "TopKMultihotTest" else "TOPK_PACK_PASS" if top == "TopKPackTest" else "TOPK_MOCK_PASS" if top == "TopKMockTest" else "TOPK_ROUTING_PASS" if top == "TopKRoutingTest" else "METADATA_ARITHMETIC_PASS")
# Invalid sidecars must stop simulation, never silently use a real/old mask.
valid_mock=(root/'test/topk-mock/499.hex').read_text()
for text, diagnostic in [('', 'expected 64 hex digits'), ('0'*64+'\n', 'cardinality differs'),
                         (valid_mock+valid_mock.splitlines()[0]+'\n', 'Unused TopK mock masks')]:
    with tempfile.TemporaryDirectory(prefix='topk-mock-invalid-') as directory:
        (Path(directory)/'499.hex').write_text(text)
        result=subprocess.run([str(out/'bf16/TopKMockTest')],cwd=directory,env=env,
                              stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=30)
        assert diagnostic in result.stdout and 'TOPK_MOCK_PASS' not in result.stdout, result.stdout
print('TOPK_MOCK_INVALID_PASS missing records, cardinality, extra records',flush=True)
rtl=out/'rtl'; rtl.mkdir(parents=True,exist_ok=True)
run(['bsc','-u','-verilog','-cpp','-Xcpp','-Wno-invalid-pp-token','-aggressive-conditions','-D','SIM_SCALAR_BITS=16','-D','SYNTHESIS',
     '-p',paths,'-bdir',rtl,'-vdir',rtl,'-info-dir',rtl,'-g','mkTopKMultihotSynthesis',root/'test/TopKMultihotSynthesis.bsv'])
rtl_text=(rtl/'mkTopKMultihotSynthesis.v').read_text()
assert '$fopen' not in rtl_text and '$fgetc' not in rtl_text and 'mock_mask' not in rtl_text
print('TOPK_HARDWARE_VALIDATION_PASS: dense 256, pack/mocks, routing, existing UnaryMap regression, synthesizable RTL',flush=True)

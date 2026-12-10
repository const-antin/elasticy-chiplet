#!/usr/bin/env python3
"""Build both standalone operators, audit them, and simulate their packaged RTL."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
REPO = ROOT.parent
HERE = Path(__file__).resolve().parent


def run(command, **kwargs):
    subprocess.run(command, check=True, **kwargs)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-dir', type=Path, default=ROOT / 'build' / 'standalone-operators')
    args = parser.parse_args()
    work = args.build_dir.resolve()
    for operator, top in [('io', 'mkStandaloneIO'), ('mo', 'mkStandaloneMO')]:
        run([sys.executable, str(HERE.parent / 'build.py'), '--top', top,
             '--source', 'rtl/operators/StandaloneOperators.bsv', '--build-dir', str(work),
             '--output', str(HERE / operator)], cwd=REPO)

    command = json.loads((work / 'command.json').read_text())
    command[command.index('-g') + 1] = 'mkStandaloneOperatorsTest'
    command[-1] = 'rtl/operators/StandaloneOperatorsTest.bsv'
    with (work / 'logs' / 'test-build.log').open('w') as log:
        run(command, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
    # Use the exact delivered operator bodies, not BSC's raw versions.
    files = {}
    for operator in ['io', 'mo']:
        for name in (HERE / operator / 'files.f').read_text().splitlines():
            path = HERE / operator / name
            if name in files and files[name].read_bytes() != path.read_bytes():
                raise RuntimeError(f'inconsistent shared module: {name}')
            files[name] = path
    harness = work / 'test-harness.v'
    harness.write_text('''module tb;
reg CLK = 0;
reg RST_N = 0;
always #5 CLK = !CLK;
initial begin repeat (3) @(negedge CLK); RST_N = 1; end
mkStandaloneOperatorsTest dut (.CLK(CLK), .RST_N(RST_N));
initial begin #10000; $display("FAIL: harness timeout"); $finish; end
endmodule
''')
    executable = work / 'standalone-test.vvp'
    run(['iverilog', '-g2012', '-s', 'tb', '-o', str(executable), str(harness),
         str(work / 'raw' / 'mkStandaloneOperatorsTest.v'), *map(str, files.values())])
    result = subprocess.run(['vvp', str(executable)], text=True, capture_output=True, timeout=60)
    output = result.stdout + result.stderr
    (work / 'logs' / 'test-simulation.log').write_text(output)
    if result.returncode or 'FAIL' in output or 'PASS: standalone' not in output:
        raise RuntimeError(output)
    print(output.strip())
    evidence = {
        'status': 'passed',
        'test': 'packaged Verilog simulation at 4096-bit tile width',
        'result': output.strip(),
        'test_source_sha256': hashlib.sha256((HERE / 'StandaloneOperatorsTest.bsv').read_bytes()).hexdigest(),
        'operator_manifests_sha256': {name: hashlib.sha256((HERE / name / 'manifest.json').read_bytes()).hexdigest()
                                      for name in ['io', 'mo']},
        'asic_technology_mapping': 'not run; external synthesis tool required',
    }
    (HERE / 'validation.json').write_text(json.dumps(evidence, indent=2) + '\n')


if __name__ == '__main__':
    main()

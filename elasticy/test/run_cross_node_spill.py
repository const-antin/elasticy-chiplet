#!/usr/bin/env python3
"""Cross-node PMU spill on the one-chip DAM design (monolithic-n4-4x4).

The PMUMaxPerformance buffer sits on P0 of node (0,0), beside its IO reader.
Within its node P0 can borrow from its MMU's embedded buffers and P1; a
buffer larger than those reaches node (1,0), P0's eastern neighbour, through
the spill lanes. Every fabric unit of the
program is in node 0, so no other traffic needs the spill lanes; the driver
counts them separately. Mocked reads carry their addresses, so the printer's
output is checked tile by tile against what the PMU was given.
"""
import argparse
import json
import os
from pathlib import Path
import re

import run_throughput_sweep as sweep

bench, backend, ROOT = sweep.bench, sweep.backend, sweep.ROOT
DESIGN = ROOT.parent / 'designs/monolithic-n4-4x4.json'
PMU, IO = (2, 1), (1, 0)
# (tiles per chunk, storage_limit): one PMU holds 1024 tiles.
CASES = [(64, 2), (1024, 2), (1024, 20)]
# One-bit scalars, as the model flows use, so both share the node classes.
SCALAR_BITS = 1


def location(x, y):
    return f'x: fromInteger({x}), y: fromInteger({y})'


def program(tiles, limit):
    source = (ROOT / bench.PROGRAM).read_text()
    source = source.replace(location(4, 9), location(*PMU)).replace(location(5, 9), location(*IO))
    return sweep.apply_self_loop(bench.parameterize(source, tiles, limit), 'baseline')


def run(point, tiles, limit, timeout):
    config = dict(grid_n=1, grid_x=4, grid_y=4, design=str(DESIGN), scalar_bits=SCALAR_BITS, opt_level=2,
                  instructions=str(point / 'instructions.hex'), data_dir=str(point),
                  run_dir=str(point / 'sim'), credits=1, period=1, max_cycles=4000000,
                  epoch_cycles=256, quiet_cycles=1100)
    sweep.write_json(point / 'runtime.json', config)
    ok, log = backend.run_config(point / 'runtime.json', timeout_secs=timeout)
    if not ok:
        raise RuntimeError(f'DAM run failed; see {log}')
    report = json.loads((point / 'sim/report.json').read_text())
    expected = {port: bench.MODES['baseline'][port](tiles) for port in ('save', 'read')}
    with (point / 'sim/chip_0.log').open() as lines:
        metrics = bench.measure(lines, expected)
        lines.seek(0)
        payloads = bench.validate_payloads(lines, tiles, 'baseline', scalar_width=SCALAR_BITS)
        lines.seek(0)
        boundaries = bench.validate_boundaries(lines, tiles, 'baseline')
    return dict(tiles=tiles, storage_limit=limit, execution_cycles=report['execution_cycles'],
                spill_transfers=report['spill_transfers'],
                boundary_transfers=report['boundary_transfers'],
                spill_sent_by_node=[node['spill_sent'] for node in report['nodes']],
                payload_correctness=payloads, boundary_correctness=boundaries, **metrics)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--work', type=Path, required=True)
    parser.add_argument('--timeout', type=float, default=7200)
    args = parser.parse_args()
    out, hardware = args.output.resolve(), args.work.resolve()
    out.mkdir(parents=True, exist_ok=False)
    sweep.snapshot(hardware)
    sweep.FLAGS = sweep.FLAGS.replace('SIM_SCALAR_BITS=4', f'SIM_SCALAR_BITS={SCALAR_BITS}')
    os.environ.update(DAM_MOCK_TENSOR_READS='address', DAM_MOCK_TENSOR_WRITES='1')
    # The printer's saves are the PMU's inputs, at the PMU's fabric location.
    bench.SAVE = re.compile(rf'VC Interconnect -> CU \[Port\s+0\]\s+\([^)]*\) to \({PMU[0]},\s*{PMU[1]}\):')
    results = []
    for tiles, limit in CASES:
        point = out / f'limit{limit}/n{tiles}'
        point.mkdir(parents=True)
        sweep.encode(hardware, program(tiles, limit), point)
        result = run(point, tiles, limit, args.timeout)
        results.append(result)
        sweep.write_json(out / 'results.json', results)
        print(json.dumps({k: v for k, v in result.items() if not k.endswith('correctness')}), flush=True)
    # Only a buffer beyond P0 and its node's embedded buffers needs the next node.
    small = results[0]
    if small['spill_transfers'] != 0:
        raise SystemExit('a buffer that fits P0 used the spill lanes')
    if results[-1]['spill_transfers'] == 0:
        raise SystemExit('the largest buffer never reached another node')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())

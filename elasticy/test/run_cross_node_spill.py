#!/usr/bin/env python3
"""Cross-node PMU spill on the one-chip DAM design (monolithic-n4-4x4).

The PMUMaxPerformance buffer sits beside a node seam in node (0,0), next to
its IO reader, on one of the two PMUs whose neighbours include another node:
P0 (tile (2,1)) borrows eastward from node (1,0)'s A, and P1 (tile (1,2))
southward from node (0,1)'s B. Within its node each can borrow only from its
MMU's buffers and the other PMU, so a buffer larger than those must cross the
seam through the spill lanes. Every fabric unit of the program is in node 0,
so no other traffic uses the spill lanes, which the driver counts
separately. Mocked reads carry their addresses, so the printer's output is
checked tile by tile against what the PMU was given.
"""
import argparse
import json
import os
from pathlib import Path
import threading

import run_throughput_sweep as sweep

bench, backend, ROOT = sweep.bench, sweep.backend, sweep.ROOT
# (seam, PMU tile, tiles per chunk, storage_limit): one PMU holds 1024 tiles.
CASES = [('east', (2, 1), 64, 2), ('east', (2, 1), 1024, 2), ('east', (2, 1), 1024, 20),
         ('south', (1, 2), 64, 2), ('south', (1, 2), 1024, 20)]


def run(driver, models, point, tiles, limit, timeout, fabric):
    report = sweep.simulate(driver, models, point, timeout, threading.Event(), fabric)
    expected = {port: bench.MODES['baseline'][port](tiles) for port in ('save', 'read')}
    with (point / fabric.log).open() as lines:
        metrics = bench.measure(lines, expected)
        lines.seek(0)
        payloads = bench.validate_payloads(lines, tiles, 'baseline', scalar_width=fabric.scalar_bits)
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
    parser.add_argument('--transport-mode', choices=('legacy', 'hybrid'), default=sweep.FABRIC.transport_mode)
    args = parser.parse_args()
    base = sweep.replace(sweep.FABRIC, transport_mode=args.transport_mode)
    out, hardware = args.output.resolve(), args.work.resolve()
    out.mkdir(parents=True, exist_ok=False)
    sweep.snapshot(hardware)
    if sweep.mock_reads(ROOT) != 'address':
        raise SystemExit('this checkout cannot give mocked reads their addresses')
    # Same build parallelism as the sweep: it is part of the node cache key.
    os.environ.update(DAM_BUILD_JOBS='8', DAM_MOCK_TENSOR_READS='address', DAM_MOCK_TENSOR_WRITES='1')
    models = sweep.prepare_models(ROOT, base)
    driver = backend.ensure_driver(ROOT)
    results = []
    for seam, pmu, tiles, limit in CASES:
        fabric = sweep.replace(base, pmu=pmu)
        bench.SAVE = fabric.save_pattern()
        source = sweep.place((ROOT / bench.PROGRAM).read_text(), fabric)
        point = out / f'{seam}/limit{limit}/n{tiles}'
        point.mkdir(parents=True)
        program = sweep.apply_self_loop(bench.parameterize(source, tiles, limit), 'baseline')
        sweep.encode(hardware, program, point, fabric)
        result = dict(seam=seam, pmu=list(pmu), **run(driver, models, point, tiles, limit, args.timeout, fabric))
        results.append(result)
        sweep.write_json(out / 'results.json', results)
        print(json.dumps({k: v for k, v in result.items() if not k.endswith('correctness')}), flush=True)
    # Only a buffer beyond its PMU and that node's other buffers needs the next node.
    failures = [f"{r['seam']} n{r['tiles']} limit{r['storage_limit']}: " +
                ('a buffer that fits its PMU used the spill lanes' if r['tiles'] == 64
                 else 'the largest buffer never reached another node')
                for r in results
                if (r['tiles'] == 64 and r['spill_transfers'] != 0)
                or (r['storage_limit'] == 20 and r['spill_transfers'] == 0)]
    if failures:
        raise SystemExit('\n'.join(failures))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())

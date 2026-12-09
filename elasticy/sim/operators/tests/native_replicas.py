#!/usr/bin/env python3
"""Stress concurrent PMU state using a completed four-node native spill fixture."""
import argparse
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('config', type=Path)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--copies', type=int, default=16)
    args = parser.parse_args()
    config = json.loads(args.config.read_text())
    assert config.get('native') and args.copies > 0
    assert [n['kind'] for n in config['nodes']] == ['Literal', 'RepeatStatic', 'Bufferize', 'Printer']
    expected = json.loads((Path(config['run_dir'])/'result.json').read_text())
    assert expected['status'] == 'complete'
    results = []
    for threads in [1, 8]:
        directory = args.out.resolve()/str(threads)
        directory.mkdir(parents=True, exist_ok=False)
        (directory/'data').mkdir()
        nodes, links = [], []
        for group in range(args.copies):
            nodes.extend(dict(node, id=group*4+i) for i, node in enumerate(config['nodes']))
            links.extend(dict(link, channel=group*3+link['channel'], source=group*4+link['source'],
                              target=group*4+link['target']) for link in config['links'])
        run = dict(config, nodes=nodes, links=links, run_dir=str(directory),
                   data_dir=str(directory/'data'), threads=threads, trace=True)
        path = directory/'runtime.json'
        path.write_text(json.dumps(run, indent=2)+'\n')
        with (directory/'run.log').open('w') as log:
            subprocess.run([str(ROOT/'runtime/target/release/elasticy-operators'), str(path)],
                           check=True, stdout=log, stderr=subprocess.STDOUT, timeout=120)
        result = json.loads((directory/'result.json').read_text())
        assert result['cycles'] == expected['cycles']
        for group in range(args.copies):
            assert result['sent'][group*4:(group+1)*4] == [65, 257, 257, 0]
            log = (directory/f'node-{group*4+2}-Bufferize.log').read_text()
            record = next(json.loads(line.split('MEMORY_TRAFFIC ', 1)[1])
                          for line in log.splitlines() if line.startswith('MEMORY_TRAFFIC '))
            assert record['offchip_reads'] == record['offchip_writes'] == 224
            assert record['neighbor_store_tiles'] == 0
        results.append(dict(threads=threads, simulation_wall_secs=result['simulation_wall_secs'],
                            cycles=result['cycles']))
    assert (args.out/'1/trace.jsonl').read_bytes() == (args.out/'8/trace.jsonl').read_bytes()
    receipt = dict(copies=args.copies, nodes=args.copies*4, pmus=args.copies,
                   spill_reads_per_pmu=224, spill_writes_per_pmu=224, trace_equal=True, results=results)
    (args.out/'comparison.json').write_text(json.dumps(receipt, indent=2)+'\n')
    print(f'PASS: {args.copies} concurrent PMU spill graphs, exact traces and spill/read counters')


if __name__ == '__main__':
    main()

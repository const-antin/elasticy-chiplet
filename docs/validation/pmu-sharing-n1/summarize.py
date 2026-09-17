"""Compare counter-observed replays with saved flash-decode baselines."""
import hashlib
import json
from pathlib import Path
import re

DEST = Path(__file__).resolve().parent
FIELDS = ('sent', 'hosted', 'neighbor_lines_read', 'loaded', 'offchip_written', 'offchip_read')

def summarize(chunks):
    run = Path(f'/tmp/pmu-sharing-n1-c{chunks}-v2-run')
    before = json.loads((DEST / f'c{chunks}-baseline-report.json').read_text())
    after = json.loads((run / 'report.json').read_text())
    assert after['grid_n'] == 1 and after['grid'] == [4, 4]
    for key in ('execution_cycles', 'global_done_cycle', 'simulated_cycles', 'boundary_transfers'):
        assert before[key] == after[key], (key, before[key], after[key])
    points = []
    extracts = []
    for chip in range(16):
        path = run / f'chip_{chip}.log'
        lines = path.read_text().splitlines()
        snapshots = [line for line in lines if line.startswith('PMU_SHARING ')]
        assert len(snapshots) == 3, (chip, snapshots)
        assert not any('ERROR:' in line or 'FAIL:' in line for line in lines)
        for line in snapshots:
            row = {key:int(value) for key,value in re.findall(r'(\w+)=(\d+)',line)}
            row.update(chip=chip, chip_x=chip % 4, chip_y=chip // 4)
            assert row['cycle'] >= after['global_done_cycle']
            points.append(row)
            extracts.append(f'chip_{chip}.log: {line}')
    totals = {key:sum(row[key] for row in points) for key in FIELDS}
    assert totals['sent'] == totals['hosted'], totals
    summary = dict(chunks=chunks, grid=[4,4], grid_n=1,
                   execution_cycles=after['execution_cycles'], baseline_cycles=before['execution_cycles'],
                   boundary_transfers=after['boundary_transfers'],
                   baseline_timing_and_boundary_count_match=True,
                   totals=totals,
                   chips_using_neighbor_storage=sorted({r['chip'] for r in points if r['sent'] or r['hosted']}),
                   pmus=points,
                   log_sha256={p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(run.glob('chip_*.log'))})
    (DEST/f'c{chunks}-sharing.json').write_text(json.dumps(summary,indent=2)+'\n')
    (DEST/f'c{chunks}-counters.txt').write_text('\n'.join(extracts)+'\n')
    (DEST/f'c{chunks}-observed-report.json').write_text(json.dumps(after,indent=2)+'\n')
    print(json.dumps({k:v for k,v in summary.items() if k not in ('pmus','log_sha256')},indent=2))

if __name__=='__main__':
    import sys
    for chunks in map(int,sys.argv[1:]): summarize(chunks)

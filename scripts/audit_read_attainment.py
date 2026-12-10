"""Audit observed read-rate attainment, including prepaid-credit request bursts."""
import argparse
import collections
import json
import re
from pathlib import Path


def audit(out, plot):
    hw = out / 'compiler'
    completion = json.loads((hw / 'output-completion-audit.json').read_text())
    assert completion['passed'] and completion['layer']['passed'] and completion['kv']['passed']
    run = Path(completion['layer']['run'])
    report = json.loads((run / 'report.json').read_text())
    runtime = json.loads((run / 'runtime-config.json').read_text())
    rates = {json.loads((Path(n['model']).parent / 'model.json').read_text())['local_memory_read_tiles_per_cycle'] for n in runtime['nodes']}
    assert rates == {1}, rates
    bandwidth = json.loads(plot.read_text())
    assert bandwidth['execution_cycles'] == report['execution_cycles']
    chiplets = report['grid'][0] * report['grid'][1]
    assert chiplets > 0
    assert bandwidth["target_tiles_per_cycle"] == chiplets
    request = re.compile(r'\[AR_TRACE CC:(\d+) file_path_id:(\d+) address:(\d+) bits:(\d+)\]')
    credit = re.compile(r'\[OC_CREDIT\] cc=(\d+) rd_grants=(\d+)')
    per_chip = []
    aggregate = collections.Counter()
    intervals = 0
    for path in sorted(run.glob('chip_*.log')):
        reads = collections.Counter()
        previous = None
        for line in path.open():
            if '[AR_TRACE ' in line:
                m = request.search(line)
                assert m, line
                cc, fid, address, bits = map(int, m.groups())
                reads[cc] += 1
                aggregate[cc] += 1
            elif '[OC_CREDIT]' in line:
                m = credit.search(line)
                assert m, line
                cc, grants = map(int, m.groups())
                if previous is not None:
                    elapsed = cc - previous[0]
                    delta = grants - previous[1]
                    assert elapsed > 0 and 0 <= delta <= elapsed, (path, previous, cc, grants)
                    intervals += 1
                previous = cc, grants
        assert previous is not None and reads, path
        per_chip.append(dict(chip=path.stem, accepted_requests=sum(reads.values()),
                             peak_requests_per_cycle=max(reads.values()),
                             cycles_above_one=sum(n > 1 for n in reads.values())))
    assert len(per_chip) == chiplets
    observed = sum(aggregate.values())
    assert observed == bandwidth['total_tensor_read_tiles'] + bandwidth['excluded_scalar_metadata_requests']
    assert completion['kv']['storage_spill_write_tiles'] == completion['kv']['storage_reload_read_tiles'] == 0
    cycles = report['execution_cycles']
    tile_reads = bandwidth['total_tensor_read_tiles']
    return dict(passed=True, scope='BSV request timing with synthetic payloads; not numerical or physical-HBM validation. Expert weight readers are trigger-only.',
                read_credit_refill_per_chiplet=1, aggregate_refill=chiplets,
                execution_cycles=cycles, setup_cycles=report['start_cycle'],
                simulator_wall_seconds=report['wall_seconds'], tensor_read_tiles=tile_reads,
                average_tensor_tiles_per_cycle=tile_reads / cycles,
                attainment_percent=100 * tile_reads / (chiplets * cycles),
                read_only_roofline_cycles=(tile_reads + chiplets - 1) // chiplets,
                peak_256_cycle_attainment_percent=bandwidth['peak_bin_mbu_percent'],
                peak_single_cycle_requests_including_metadata=max(aggregate.values()),
                peak_single_chip_requests=max(c['peak_requests_per_cycle'] for c in per_chip),
                verified_credit_sample_intervals=intervals,
                burst_interpretation='Each IO endpoint retains prepaid credits, so accepted-request bursts can exceed the refill rate. Credit samples verify the refill bound; requests are not hard-shaped to one per cycle.',
                kv_read_tiles=completion['kv']['kv_reads'],
                duplicate_kv_reads=completion['kv']['duplicate_logical_reads'],
                missing_kv_reads=completion['kv']['missing_logical_reads'],
                spill_tiles=0, reload_tiles=0, per_chip=per_chip,
                phase_reads=bandwidth['phases'])


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--plot-data', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    result = audit(args.out, args.plot_data)
    args.output.write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps({k:v for k,v in result.items() if k not in ('per_chip','phase_reads')}, indent=2))

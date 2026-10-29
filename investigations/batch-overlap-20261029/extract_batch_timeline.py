#!/usr/bin/env python3
"""Bin accepted read requests by owning phase from audited DAM logs (stdlib only)."""
import argparse
import json
from pathlib import Path
import re
import subprocess


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--point', type=Path, required=True)
    p.add_argument('--output', type=Path, required=True)
    p.add_argument('--bin-cycles', type=int, default=256)
    a = p.parse_args()
    assert a.bin_cycles > 0
    status = json.loads((a.point/'status.json').read_text())
    assert status['state'] == 'passed'
    runs = list(a.point.glob('hwsim/dam/run-*/report.json'))
    assert len(runs) == 1
    run = runs[0].parent
    report = json.loads(runs[0].read_text())
    duration = report['execution_cycles']
    assert duration == status['execution_cycles']
    manifest = json.loads((a.point/'step/gpt_oss_layer_manifest.json').read_text())
    fp = manifest['flashdecode']['phase_groups']
    names = ['QKV projection', 'Query assembly', 'Local FlashDecode', 'Attention merge + normalization',
             'Output projection + router', 'Expert FFN + mixture', 'Final residual', 'Scalar metadata']
    contexts = {0:0, 1:1, fp['local']:2, fp['normalize']:3, fp['normalize']+1:4, 20:5, 21:6}
    contexts.update({c:3 for c in fp['merge_levels'] if c != fp['local']})
    packing = json.loads((a.point/'hwsim/packing-final-details.json').read_text())
    group_phase = {g['group']:contexts[g['context']] for g in packing}
    configs = (a.point/'hwsim/graph/PackedConfigs.bsv').read_text()
    readers = {}
    for m in re.finditer(r'Reconfigurable\w+_Config config_(\d+) = (.*?)\n \};', configs, re.S):
        body = m[2]
        if 'direction: tagged Read' not in body:
            continue
        fid = int(re.search(r'file_path_id: (\d+)', body)[1])
        assert fid not in readers
        readers[fid] = group_phase[int(m[1])] if 'scalar_metadata: False' in body else 7
    edges = list(range(0, duration, a.bin_cycles)) + [duration]
    counts = [[0]*(len(edges)-1) for _ in names]
    logs = sorted(run.glob('chip_*.log'))
    chips = report['grid'][0]*report['grid'][1]
    assert len(logs) == chips
    trace = re.compile(r'\[AR_TRACE CC:(\d+) file_path_id:(\d+) address:(\d+) bits:(\d+)\]')
    kv_ids = {s['node_id'] for s in manifest['streams'] if s['category'] == 'kv_read'}
    kv_count = 0
    bits_counts = {}
    proc = subprocess.Popen(['rg','--no-filename','AR_TRACE',*[str(f) for f in logs]], stdout=subprocess.PIPE, text=True)
    for line in proc.stdout:
        m = trace.search(line)
        assert m, line[:100]
        cc, fid, address, bits = map(int,m.groups())
        t = cc-report['start_cycle']
        assert 0 <= t < duration
        phase = readers[fid]
        assert bits == 256 or phase == 7
        counts[phase][t//a.bin_cycles] += 1
        bits_counts[str(bits)] = bits_counts.get(str(bits),0)+1
        kv_count += fid in kv_ids
    assert proc.wait() == 0
    audit = json.loads((run/'bounded-attention-audit.json').read_text())
    assert kv_count == audit['kv_reads']
    assert audit['storage_spill_write_tiles'] == audit['storage_reload_read_tiles'] == 0
    completion = json.loads((a.point/'hwsim/output-completion-audit.json').read_text())
    assert completion['passed']
    full = json.loads((a.point/'full-run-mbu.json').read_text())
    total = sum(map(sum,counts))
    assert total == full['total_read_beats']
    result = dict(batch_size=manifest.get('batch_size',1), overlap_attention_merge=manifest.get('overlap_attention_merge',False), point=a.point.name, source=str(a.point), run=run.name, chiplets=chips,
                  execution_cycles=duration, bin_cycles=a.bin_cycles, bins=edges, phases=names,
                  phase_read_counts=counts, total_reads=total, read_counts_by_bits=bits_counts,
                  kv_read_tiles=kv_count, mean_utilization=total/(duration*chips),
                  context=manifest['context'], start_cycle=report['start_cycle'],
                  definition='Accepted external read requests / (bin cycles × chiplets); metadata and padding included; writes excluded. Phase is reader ownership, not compute activity. Execution only; synthetic-payload BSV timing.')
    a.output.parent.mkdir(parents=True,exist_ok=True)
    a.output.write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps({k:result[k] for k in ['point','execution_cycles','total_reads','mean_utilization']}))


if __name__ == '__main__':
    main()

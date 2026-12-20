"""Audit issued refresh commands, rather than only the configured policy."""
import csv
import hashlib
import json
import math
import os
import subprocess
from collections import Counter, defaultdict
from pathlib import Path


def audit(config, reference, out, env):
    config, reference, out = Path(config), Path(reference), Path(out)
    out.mkdir(parents=True, exist_ok=True)
    cfg = json.loads(config.read_text())
    controllers = cfg['memory_system']['controllers']
    modes = {c['refresh_manager']['impl'] for c in controllers}
    if len(modes) != 1 or not modes <= {'AllBank', 'HBM34PerBankRefresh', 'HBMPerBankRefresh'}:
        raise ValueError('Refresh audit requires one supported enabled refresh policy')
    mode = next(iter(modes))
    per_bank = mode in ('HBM34PerBankRefresh', 'HBMPerBankRefresh')
    for c in controllers:
        c['controller_plugins'] = [dict(impl='CmdTraceRecorder',
                                        path=str(out/'commands'), binary=False)]
    traced_config = out/'traced-config.json'
    traced_config.write_text(json.dumps(cfg))
    run_env = dict(env, ELASTICY_RAMULATOR_CONFIG=str(traced_config))
    run_env.pop('RAMIO_TRACE_DIR', None)
    # 64 MiB takes many refresh periods, avoiding a misleading pre-refresh burst.
    with (out/'run.log').open('w') as log:
        subprocess.run([str(reference), '4', '32768'], env=run_env, cwd=out,
                       stdout=log, stderr=subprocess.STDOUT, check=True)
    rows = []
    total_rd = 0
    for ch, controller in enumerate(controllers):
        path = out/f'commands.ch{ch}'
        refreshes = defaultdict(list)
        commands = Counter()
        last_clock = 0
        with path.open() as f:
            for row in csv.DictReader(f):
                command, clock = row['command'], int(row['clock'])
                commands[command] += 1
                last_clock = max(last_clock, clock)
                if command == ('REFpb' if per_bank else 'REFab'):
                    fields = ('PseudoChannel', 'Sid', 'BankGroup', 'Bank') if per_bank else ('PseudoChannel',)
                    refreshes[tuple(int(row[k]) for k in fields)].append(clock)
        counts = controller['dram']['org']['count']
        expected_targets = math.prod(counts[1:5]) if per_bank else counts[1]
        assert len(refreshes) == expected_targets, (ch, len(refreshes), expected_targets)
        trefi = controller['dram']['timing'][23 if mode == 'HBMPerBankRefresh' else 26]
        # One interval of end-of-run/deferred-boundary slack; no unbounded debt.
        minimum = max(1, last_clock//trefi-1)
        assert min(map(len, refreshes.values())) >= minimum, (ch, minimum)
        gaps = [b-a for times in refreshes.values() for a, b in zip(times, times[1:])]
        assert gaps and max(gaps) <= 2*trefi, (ch, max(gaps))
        expected_read_commands = 2097152//len(controllers)
        assert commands['RD'] == expected_read_commands
        assert commands['REFab' if per_bank else 'REFpb'] == 0
        total_rd += commands['RD']
        rows.append(dict(channel=ch, targets=len(refreshes),
                         min_refreshes=min(map(len, refreshes.values())),
                         max_refreshes=max(map(len, refreshes.values())),
                         max_gap_ticks=max(gaps), commands=dict(commands),
                         trace_sha256=hashlib.sha256(path.read_bytes()).hexdigest()))
        path.unlink()  # Keep the audit and hashes, not millions of RD trace rows.
    assert total_rd == 2097152
    result = dict(mode=mode, channels=len(controllers), bytes=67108864,
                  issued_reads=total_rd, rows=rows, pass_=True)
    (out/'audit.json').write_text(json.dumps(result, indent=2)+'\n')
    return result

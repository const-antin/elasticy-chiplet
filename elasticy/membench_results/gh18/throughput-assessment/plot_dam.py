#!/usr/bin/env python3
"""Render the complete current DAM sweep, historical comparison, and shuffle.

Usage: plot_dam.py --results DIR --shuffle DIR
Historical inputs are preserved separately; no historical timings fill missing
current points. Only a complete fresh run may become the current assessment.
"""
import argparse
import csv
import hashlib
import json
import os
from pathlib import Path
import re
import sys
import time

DEST = Path(__file__).resolve().parent
ROOT = DEST.parents[2]
sys.path.insert(0, str(ROOT / 'test'))
from compare_membench import load, load_pdf_reference, compare
os.environ.setdefault('MPLCONFIGDIR', '/private/tmp/gh33-mpl')
os.environ.setdefault('XDG_CACHE_HOME', '/private/tmp/gh33-cache')
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
from matplotlib.backends.backend_pdf import PdfPages
from matplotlib.lines import Line2D


def per_run_rows(shuffle):
    """Each fixture repeats identical traffic; keep both measured runs visible."""
    rows = []
    for case in shuffle:
        rounds = case['rounds']
        if (rounds != 2 or len(case['windows']) != rounds
                or {w['round'] for w in case['windows']} != {0, 1}
                or case['inputs'] % rounds or case['outputs'] % rounds):
            raise ValueError(f"Invalid per-run evidence: {case['case']}")
        for window in case['windows']:
            inputs, outputs = case['inputs'] // rounds, case['outputs'] // rounds
            store_span = window['input_last'] - window['input_first']
            read_span = window['output_last'] - window['output_first']
            if min(store_span, read_span) < 0:
                raise ValueError(f"Reversed window: {case['case']}")
            rows.append(dict(case=case['case'], run=window['round'] + 1,
                             inputs=inputs, outputs=outputs, **window,
                             input_flits_per_cycle=inputs / store_span if store_span else None,
                             copies_per_store_cycle=outputs / store_span if store_span else None,
                             output_flits_per_cycle=outputs / read_span if read_span else None))
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--results', type=Path, required=True)
    parser.add_argument('--shuffle', type=Path, required=True)
    args = parser.parse_args()
    results, shuffle_dir = args.results.resolve(), args.shuffle.resolve()
    for directory, count in ((results, 104), (shuffle_dir, 40)):
        status = json.loads((directory / 'status.json').read_text())
        if status['state'] != 'complete' or status['completed'] != count or status['failures']:
            raise ValueError(f'Incomplete sweep: {directory}')
    current = load(results, 'dam')
    prior, sources = load_pdf_reference(DEST)
    comparison = compare(prior, current)
    # Original issue-opening evidence is the dotted reference, including the
    # original archived baseline, then payload-checked historical reconstruction.
    original = {}
    original_paths = [ROOT / f'membench_results/storage_limit_{limit}/results.json' for limit in (2, 20)]
    original_paths += sorted((DEST.parent / 'issue-open/full').rglob('results.json'))
    for path in original_paths:
        r = json.loads(path.read_text())
        for p in r['points']:
            for port in ('save', 'read'):
                original[r.get('mode', 'baseline'), r['storage_limit'], p['tiles'], port] = p[port]
    shuffle = json.loads((shuffle_dir / 'results.json').read_text())
    if len(shuffle) != 40 or len({r['case'] for r in shuffle}) != 40 or any(r['status'] != 'passed' for r in shuffle):
        raise ValueError('Incomplete or duplicate shuffle evidence')
    shuffle_runs = per_run_rows(shuffle)
    (DEST / 'shuffle-per-run.json').write_text(json.dumps(shuffle_runs, indent=2) + '\n')
    with (DEST / 'shuffle-per-run.csv').open('w', newline='') as handle:
        writer = csv.DictWriter(handle, fieldnames=list(shuffle_runs[0]))
        writer.writeheader()
        writer.writerows(shuffle_runs)
    provenance = json.loads((results / 'provenance.json').read_text())
    configs = [('baseline', 2), ('baseline', 20), ('accum_chunk', 2), ('accum_chunk', 20),
               ('accum_group', 2), ('accum_group', 20), ('repeat', 2), ('repeat', 20),
               ('retile_l2b', 20), ('retile_b2l', 20)]
    labels = dict(baseline='Bufferize', accum_chunk='Chunk accumulation', accum_group='Group accumulation',
                  repeat='Repeat', retile_l2b='Retile linear → blocked', retile_b2l='Retile blocked → linear')
    colors = dict(save='#1769aa', read='#df7c18')
    rows = []
    for row in comparison:
        key = row['mode'], row['limit'], row['tiles'], row['port']
        row['reference_source'] = sources[key]
        row['change_percent'] = (row['after']/row['before']-1)*100
        row['original'] = original.get(key, {}).get('throughput')
        rows.append(row)
    summary = dict(revision=provenance['revision'], topology=provenance['backend'], grid=[4, 4], grid_n=1,
                   cases=104, rates=len(rows), improved=sum(r['extra_cycles'] < 0 for r in rows),
                   unchanged=sum(r['extra_cycles'] == 0 for r in rows),
                   slower=sum(r['extra_cycles'] > 0 for r in rows),
                   above_0_9=sum(r['after'] > .9 for r in rows), shuffle_cases=40,
                   comparison_note='Historical full fabric vs current 4x4 DAM: topology and revision both differ.', rows=rows)
    (DEST / 'dam-comparison.json').write_text(json.dumps(summary, indent=2) + '\n')
    with (DEST / 'dam-comparison.csv').open('w') as handle:
        writer = csv.DictWriter(handle, fieldnames=list(rows[0]))
        writer.writeheader(); writer.writerows(rows)
    with PdfPages(DEST / 'throughput.pdf') as pdf:
        fig, axes = plt.subplots(5, 2, figsize=(14, 17), sharey=True)
        for ax, (mode, limit) in zip(axes.flat, configs):
            ports = ['save'] if mode.startswith('accum') else ['read'] if mode == 'repeat' else ['save', 'read']
            for port in ports:
                for data, style, marker in ((original, ':', 'o'), (current, '-', 's')):
                    points = sorted((key[2], value['throughput']) for key, value in data.items()
                                    if key[:2] == (mode, limit) and key[3] == port and key in current)
                    if points:
                        x, y = zip(*points)
                        ax.plot(x, y, style, marker=marker, color=colors[port], markersize=4,
                                markerfacecolor='none' if style == ':' else colors[port])
            ax.axhline(.9, color='gray', linestyle='--', linewidth=.8)
            ax.set(xscale='log', ylim=(0, 1.08), title=f'{labels[mode]} · limit {limit}', xlabel='Tiles per chunk (N)')
            ax.set_xticks([1, 4, 16, 64, 256, 1024], labels=['1', '4', '16', '64', '256', '1024'])
            ax.grid(alpha=.2)
        for ax in axes[:, 0]:
            ax.set_ylabel('Data flits / (last − first cycle)')
        fig.legend(handles=[Line2D([], [], color='gray', linestyle=':', label='Issue opening · historical full fabric'),
                            Line2D([], [], color='gray', label='Fresh current · DAM 4×4, GRID_N=1'),
                            Line2D([], [], color=colors['save'], label='Store'), Line2D([], [], color=colors['read'], label='Read')],
                   loc='upper center', bbox_to_anchor=(.5, .96), ncol=2)
        fig.suptitle('PMU throughput · complete fresh DAM sweep', fontsize=19, y=.99)
        fig.text(.5, .025, f"Revision {provenance['revision'][:8]} · 104/104 cases · 142 target rates · 4-bit scalars\n"
                 'Topology differs from the historical reference; differences do not isolate hardware regressions.\n'
                 'Windows include inter-chunk gaps. Retile N ≥ 512 excluded. Dashed horizontal line: 0.9 stretch goal.\n'
                 'Existing-mode tensor reads are mocked to zero; payload/count checks cannot detect zero-tile reordering.',
                 ha='center', fontsize=9)
        fig.tight_layout(rect=[0, .085, 1, .92]); pdf.savefig(fig)
        fig.savefig(DEST / 'throughput.png', dpi=140); plt.close(fig)

        fig, axes = plt.subplots(1, 3, figsize=(16, 5.8))
        metrics = [('input_flits_per_cycle', 'Accepted input flits'),
                   ('copies_per_store_cycle', 'Destination copies / PMU input window'),
                   ('output_flits_per_cycle', 'Output flits')]
        for fanout, color in ((1, '#1769aa'), (2, '#df7c18'), (4, '#31925c')):
            for ax, (metric, title) in zip(axes, metrics):
                for run, style in ((1, '-o'), (2, '--x')):
                    points = sorted((int(r['case'].split('_n')[1]), r) for r in shuffle_runs
                                    if r['case'].startswith(f'throughput_f{fanout}_') and r['run'] == run)
                    ax.plot([n for n, _ in points], [r[metric] for _, r in points], style,
                            color=color, label=f'Fanout {fanout} · run {run}')
                ax.set(title=title, xlabel='Logical tiles per region (4 physical flits/tile)', xscale='log', ylabel='Flits / (last − first cycle)')
                ax.grid(alpha=.2)
        for ax in axes:
            ax.axhline(.9, color='gray', linestyle='--', linewidth=.8)
            ax.legend()
        fig.suptitle('Shuffle · per-run throughput · DAM 4×4, GRID_N=1', fontsize=17)
        fig.text(.5, .025, 'Separate first-to-last data windows for each run; reconfiguration gaps excluded, within-run gaps retained.\n'
                 'File replay source and stalled Printer sink; production PMU, scheduling, fabric and spill paths.\n'
                 'All cases check nonuniform payload order, physical/logical stops, two end tokens and fabric completion.', ha='center', fontsize=9)
        fig.tight_layout(rect=[0, .15, 1, .93]); pdf.savefig(fig)
        fig.savefig(DEST / 'shuffle-throughput.png', dpi=150); plt.close(fig)
        for start in range(0, len(rows), 28):
            page = rows[start:start+28]
            cells = [[r['mode'], r['limit'], r['tiles'], r['port'], f"{r['before']:.5f}",
                      f"{r['after']:.5f}", f"{r['change_percent']:+.2f}%"] for r in page]
            fig, ax = plt.subplots(figsize=(14, 10)); ax.axis('off')
            table = ax.table(cellText=cells, colLabels=['Mode', 'Limit', 'N', 'Port', 'Previous PDF', 'Fresh DAM', 'Change'],
                             cellLoc='center', bbox=[0, .05, 1, .88])
            table.auto_set_font_size(False); table.set_fontsize(10)
            fig.suptitle(f'All target rates · {start+1}–{start+len(page)} of 142')
            fig.text(.5, .02, 'Previous PDF combines historical full-fabric revisions. Fresh DAM has no historical fallback.', ha='center')
            pdf.savefig(fig); plt.close(fig)
    inputs = {}
    for path in [*results.rglob('results.json'), results / 'provenance.json',
                 shuffle_dir / 'results.json', shuffle_dir / 'provenance.json', *original_paths]:
        inputs[str(path.relative_to(ROOT))] = hashlib.sha256(path.read_bytes()).hexdigest()
    # Preserve old hashes for the archived comparison loader.
    graph = json.loads((DEST / 'graph-inputs.json').read_text())
    graph.update(scope='Fresh 104-case DAM + 40 shuffle cases; historical reference explicitly labeled',
                 updated_unix=time.time(), latest_candidate_cases=104, shuffle_cases=40, assessment_cases=144,
                 latest_candidate_revision=provenance['revision'],
                 shuffle_window='per-run first-to-last; both runs shown separately',
                 current_topology=dict(grid_x=4, grid_y=4, grid_n=1, backend='DAM'),
                 dam_input_sha256=inputs, latest_dam_results=str(results.relative_to(DEST)),
                 latest_shuffle_results=str(shuffle_dir.relative_to(DEST)))
    (DEST / 'graph-inputs.json').write_text(json.dumps(graph, indent=2) + '\n')
    (DEST / 'latest-dam.json').write_text(json.dumps(dict(results=str(results.relative_to(DEST)),
                                                       shuffle=str(shuffle_dir.relative_to(DEST))), indent=2) + '\n')
    print(json.dumps({k: v for k, v in summary.items() if k != 'rows'}, indent=2))


if __name__ == '__main__':
    main()

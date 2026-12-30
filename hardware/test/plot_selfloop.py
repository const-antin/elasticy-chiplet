#!/usr/bin/env python3
"""Plot the self-loop-only PMU throughput sweep (Issue #33).

Every point is an INTERNAL (self) token loop -- external loops are bounded by
interconnect latency and are deliberately not measured.

Each port is drawn against its own achievable ceiling, because several modes
cannot reach 1.0 by construction: a scalar reduction emits one tile per N, a
grouped reduction one per ACCUM_CHUNKS, and a repeat replays each tile R times.
The ceiling is derived from the mode's own declared flit counts rather than
hardcoded, so it stays correct if the benchmark shape changes.

Usage:
    python3 hardware/test/plot_selfloop.py --results DIR [--out DIR] [--summary-md FILE]
"""
import argparse
import json
import os
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
HARDWARE_ROOT = HERE.parent
sys.path.insert(0, str(HARDWARE_ROOT))
os.environ.setdefault('MPLCONFIGDIR', '/tmp/mpl-cache-pmu-perf')

import membench as bench
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
from matplotlib.lines import Line2D

STORE, READ, CEIL = '#2a78d6', '#eb6834', '#1baf7a'
INK, INK2, MUTED = '#0b0b0b', '#52514e', '#898781'
GRID, AXIS, SURFACE = '#e1e0d9', '#c3c2b7', '#fcfcfb'

plt.rcParams.update({
    'font.family': 'sans-serif',
    'font.sans-serif': ['Helvetica Neue', 'Helvetica', 'Arial', 'DejaVu Sans'],
    'figure.facecolor': SURFACE, 'axes.facecolor': SURFACE,
    'axes.edgecolor': AXIS, 'axes.labelcolor': INK2, 'axes.titlecolor': INK,
    'xtick.color': MUTED, 'ytick.color': MUTED,
    'text.color': INK, 'grid.color': GRID, 'axes.linewidth': .8,
})

TITLES = {
    'baseline': 'Bufferize', 'accum_chunk': 'Scalar (chunk) accumulation',
    'accum_group': 'Grouped accumulation', 'repeat': 'Repeat',
    'passthrough': 'Passthrough',
    'retile_l2b': 'Retile linear-to-blocked', 'retile_b2l': 'Retile blocked-to-linear',
    'shuffle': 'Shuffle (multi-bucket MoE)',
    'retile_streamify': 'RetileStreamify (SplitRows 16->8)',
    'accum_retile': 'AccumRetile (AccumRows 8->16)',
    'retile_transpose': 'RetileTranspose (Diagonal Reblock 16x16)',
}


def ceilings(mode, n):
    """Per-port achievable rate: the busier port sets the pace at 1 tile/cycle."""
    spec = bench.MODES[mode]
    save, read = spec['save'](n), spec['read'](n)
    pace = max(save, read)
    return save / pace, read / pace


def load(results):
    points = {}
    topology = {}
    for path in sorted(Path(results).rglob('results.json')):
        doc = json.loads(path.read_text())
        if not topology and isinstance(doc.get('topology'), dict):
            topology = doc['topology']
        mode, limit = doc.get('mode', 'baseline'), doc['storage_limit']
        for p in doc['points']:
            assert p.get('token_loop', 'internal') == 'internal', \
                f'non-self-loop point in {path}: {p.get("token_loop")}'
            row = {}
            for port in ('save', 'read'):
                m = p[port]
                span = m['last_cycle'] - m['first_cycle'] + 1
                row[port] = m['count'] / span if span > 0 else None
                row[port + '_count'] = m['count']
                row[port + '_bubbles'] = span - m['count']
            row['payload'] = p['payload_correctness']['status']
            row['boundary'] = p['boundary_correctness']['status']
            row['cycles'] = p['execution_cycles']
            points[(mode, limit, p['tiles'])] = row
    return points, topology


def format_markdown_summary(pts, topology, failures):
    total = len(pts)
    clean = sum(1 for r in pts.values()
                if r['payload'] == 'passed' and r['boundary'] == 'passed')
    design = topology.get('design', 'monolithic-n4-4x4')
    gx = topology.get('grid_x', 4)
    gy = topology.get('grid_y', 4)
    gn = topology.get('grid_n', 1)
    bits = topology.get('scalar_bits', 1)
    transport = topology.get('transport_mode', 'hybrid')

    lines = [
        '## PMU Throughput Sweep (Self-Loop)',
        '',
        f'- **Topology:** `{design}` ({gx}×{gy}, `GRID_N={gn}`, `{transport}`, `{bits}`-bit lanes)',
        f'- **Correctness:** `{clean}/{total}` points passed payload & boundary checks',
        '',
        '| Mode | Limit | N | Store tx | Store ceil | Read tx | Read ceil | Cycles | Status |',
        '| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |',
    ]
    for mode in bench.MODES:
        for limit in bench.MODES[mode]['limits']:
            ns = sorted(n for (m, l, n) in pts if (m, l) == (mode, limit))
            for n in ns:
                r = pts[(mode, limit, n)]
                sc, rc = ceilings(mode, n)
                stx = f"{r['save']:.3f}" if r['save'] is not None else 'n/a'
                rtx = f"{r['read']:.3f}" if r['read'] is not None else 'n/a'
                ok = (r['payload'] == 'passed' and r['boundary'] == 'passed')
                status = 'PASS' if ok else f"FAIL ({r['payload']}/{r['boundary']})"
                lines.append(
                    f"| {TITLES.get(mode, mode)} | {limit} | {n} | {stx} | {sc:.3f} | {rtx} | {rc:.3f} | {r['cycles']} | {status} |"
                )
    if failures:
        lines.append('')
        lines.append('### Correctness Failures')
        for mode, limit, n, payload, boundary in failures:
            lines.append(f'- `{mode}/limit{limit}/n{n}`: payload={payload}, boundary={boundary}')
    lines.append('')
    lines.append('_Download the `pmu-perf-sweep` artifact for `selfloop-throughput.png`, `selfloop-throughput.pdf`, and `selfloop-sweep.json`._')
    lines.append('')
    return '\n'.join(lines)


def load_flat_or_dir(target: Path):
    """Load either a selfloop-sweep.json flat export or a sweep results directory."""
    if target.is_file():
        raw = json.loads(target.read_text())
        pts = {}
        for key, row in raw.items():
            mode, lim_s, n_s = key.split('/')
            pts[(mode, int(lim_s.replace('limit', '')), int(n_s.replace('n', '')))] = row
        return pts
    pts, _ = load(target)
    return pts


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--results', type=Path, required=True)
    ap.add_argument('--out', type=Path, default=HERE)
    ap.add_argument('--summary-md', type=Path, default=None,
                    help='Optional path (e.g. $GITHUB_STEP_SUMMARY) to append a Markdown summary table.')
    ap.add_argument('--baseline', type=Path, default=None,
                    help='Optional baseline selfloop-sweep.json (or results dir) to overlay with dashed circles.')
    ap.add_argument('--baseline-label', type=str, default='Old Monolith (chiplet-main)')
    ap.add_argument('--reference', type=Path, default=None,
                    help='Optional historical reference selfloop-sweep.json to overlay with dotted triangles.')
    ap.add_argument('--reference-label', type=str, default='Issue #33 Baseline (89129161)')
    ap.add_argument('--current-label', type=str, default=None,
                    help='Optional label prefix for the primary curves when overlays are active.')
    args = ap.parse_args()
    pts, topology = load(args.results)
    base_pts = load_flat_or_dir(args.baseline) if args.baseline is not None else {}
    ref_pts = load_flat_or_dir(args.reference) if args.reference is not None else {}
    has_overlay = bool(base_pts or ref_pts)
    args.out.mkdir(parents=True, exist_ok=True)

    panels = [(m, l) for m in bench.MODES for l in bench.MODES[m]['limits']]
    rows = (len(panels) + 1) // 2
    top_pad = 2.35 if has_overlay else 2.05
    total_h = 3.6 * rows + (2.50 if has_overlay else 2.2)
    fig = plt.figure(figsize=(15.8 if has_overlay else 15.5, total_h))
    gs = fig.add_gridspec(rows, 2, hspace=.52, wspace=.17,
                          left=.058, right=.978,
                          top=1 - top_pad / total_h,
                          bottom=1.55 / total_h)

    failures = []
    for i, (mode, limit) in enumerate(panels):
        ax = fig.add_subplot(gs[i // 2, i % 2])
        ns = sorted(n for (m, l, n) in pts if (m, l) == (mode, limit))
        if not ns:
            # Partial sweep: keep the panel so the layout is stable, but a log
            # axis with no positive data raises.
            ax.set_title(f'{TITLES.get(mode, mode)} · storage limit {limit}', fontsize=11.5,
                         fontweight='600', loc='left', pad=8)
            ax.text(.5, .5, 'not yet measured', transform=ax.transAxes,
                    ha='center', va='center', fontsize=10, color=MUTED)
            ax.set_xticks([]); ax.set_yticks([])
            for s in ('top', 'right', 'left', 'bottom'):
                ax.spines[s].set_visible(False)
            continue
        for port, colour, old_col, label in (
            ('save', STORE, '#1e5aa8', 'store'),
            ('read', READ, '#b84618', 'read'),
        ):
            if ref_pts:
                xs_r = [n for n in ns if (mode, limit, n) in ref_pts and ref_pts[(mode, limit, n)].get(port) is not None]
                if xs_r:
                    ys_r = [ref_pts[(mode, limit, n)][port] for n in xs_r]
                    ax.plot(xs_r, ys_r, ls=(0, (1.5, 2.0)), marker='^', ms=4.6, lw=1.35,
                            color=old_col, alpha=.52, mfc=SURFACE, mew=1.0, zorder=2.6)
            if base_pts:
                xs_b = [n for n in ns if (mode, limit, n) in base_pts and base_pts[(mode, limit, n)].get(port) is not None]
                if xs_b:
                    ys_b = [base_pts[(mode, limit, n)][port] for n in xs_b]
                    ax.plot(xs_b, ys_b, ls=(0, (4.2, 2.2)), marker='o', ms=5.2, lw=1.65,
                            color=old_col, alpha=.82, mfc=SURFACE, mew=1.25, zorder=3.2)
                if port == 'save':
                    for n in ns:
                        rb = base_pts.get((mode, limit, n))
                        if rb and (rb.get('payload', 'passed') != 'passed' or rb.get('boundary', 'passed') != 'passed'):
                            ax.plot(n, .08, marker='X', ms=8.5, color='#b02a2a', mfc=SURFACE, mew=1.4, zorder=5.8)
            xs = [n for n in ns if pts[(mode, limit, n)][port] is not None]
            ys = [pts[(mode, limit, n)][port] for n in xs]
            ax.plot(xs, ys, '-', marker='s', ms=5.5, lw=2.25, color=colour,
                    label=label, zorder=4.5, mec=SURFACE, mew=1.1)
            cs = [ceilings(mode, n)[0 if port == 'save' else 1] for n in xs]
            if any(abs(c - 1.0) > 1e-9 for c in cs):
                ax.plot(xs, cs, ls=(0, (3, 2)), lw=1.35 if has_overlay else 1.5,
                        color=colour, alpha=.40 if has_overlay else .55,
                        zorder=1.8)
        for n in ns:
            r = pts[(mode, limit, n)]
            if r['payload'] != 'passed' or r['boundary'] != 'passed':
                failures.append((mode, limit, n, r['payload'], r['boundary']))
                ax.plot(n, .05, marker='x', ms=10, color='#d03b3b', zorder=6)
        ax.axhline(.9, color=AXIS, lw=1, ls=(0, (4, 3)), zorder=1)
        ax.set_xscale('log', base=2)
        ax.set_xticks(ns)
        ax.set_xticklabels([str(n) for n in ns], fontsize=8.5)
        ax.set_ylim(0, 1.08)
        ax.set_xlabel('tiles per chunk (N)', fontsize=9)
        ax.set_ylabel('inclusive throughput', fontsize=9)
        ax.set_title(f'{TITLES.get(mode, mode)} · storage limit {limit}', fontsize=11.5,
                     fontweight='600', loc='left', pad=8)
        ax.grid(True, axis='y', lw=.7, alpha=.9)
        ax.set_axisbelow(True)
        for s in ('top', 'right'):
            ax.spines[s].set_visible(False)

    cur_prefix = f'{args.current_label} ' if (has_overlay and args.current_label) else ('Modular 9-Synth ' if has_overlay else '')
    cur_suffix = ' (new)' if has_overlay else ' port'
    handles = [Line2D([], [], color=STORE, lw=2.4, marker='s', ms=6, label=f'{cur_prefix}Store{cur_suffix}'),
               Line2D([], [], color=READ, lw=2.4, marker='s', ms=6, label=f'{cur_prefix}Read{cur_suffix}')]
    if base_pts:
        handles += [
            Line2D([], [], color='#1e5aa8', lw=1.7, ls=(0, (4.2, 2.2)), marker='o', ms=5.5,
                   mfc=SURFACE, mew=1.25, label=f'{args.baseline_label} Store'),
            Line2D([], [], color='#b84618', lw=1.7, ls=(0, (4.2, 2.2)), marker='o', ms=5.5,
                   mfc=SURFACE, mew=1.25, label=f'{args.baseline_label} Read'),
        ]
    if ref_pts:
        handles += [
            Line2D([], [], color='#1e5aa8', lw=1.35, ls=(0, (1.5, 2.0)), marker='^', ms=5.0,
                   mfc=SURFACE, mew=1.0, alpha=.65, label=f'{args.reference_label} Store'),
            Line2D([], [], color='#b84618', lw=1.35, ls=(0, (1.5, 2.0)), marker='^', ms=5.0,
                   mfc=SURFACE, mew=1.0, alpha=.65, label=f'{args.reference_label} Read'),
        ]
    handles += [
        Line2D([], [], color=MUTED, lw=1.5, ls=(0, (3, 2)),
               label='achievable ceiling (< 1.0)' if has_overlay else 'achievable ceiling (where below 1.0)'),
        Line2D([], [], color=AXIS, lw=1, ls=(0, (4, 3)), label='0.9 stretch goal'),
    ]
    fig.legend(handles=handles, frameon=False, fontsize=9.3 if has_overlay else 10, ncol=4,
               loc='upper center', bbox_to_anchor=(.5, 1 - (0.98 if has_overlay else 1.08) / total_h),
               labelcolor=INK2, columnspacing=1.8 if has_overlay else 2.4,
               handlelength=2.6 if has_overlay else 2.0)

    total = len(pts)
    clean = sum(1 for r in pts.values()
                if r['payload'] == 'passed' and r['boundary'] == 'passed')
    design = topology.get('design', 'monolithic-n4-4x4')
    gx = topology.get('grid_x', 4)
    gy = topology.get('grid_y', 4)
    gn = topology.get('grid_n', 1)
    bits = topology.get('scalar_bits', 1)
    h = total_h
    title_txt = (
        'PMU throughput — self-loop sweep on the small-stream pool (Modular 9-Synth vs. Old PMU)'
        if has_overlay else
        'PMU throughput — self-loop sweep on the small-stream pool'
    )
    fig.text(.058, 1 - .30 / h, title_txt,
             fontsize=17.5 if has_overlay else 19, fontweight='700', color=INK)
    if has_overlay:
        sub_parts = [
            f'DAM backend, {design} ({gx}x{gy} fabric, GRID_N={gn}, {bits}-bit lanes).',
            f'Modular 9-Synth: {clean}/{total} PASS (solid squares)',
        ]
        if base_pts:
            base_clean = sum(1 for r in base_pts.values()
                             if r.get('payload', 'passed') == 'passed' and r.get('boundary', 'passed') == 'passed')
            sub_parts.append(f'vs. {args.baseline_label}: {base_clean}/{len(base_pts)} PASS (dashed circles)')
        if ref_pts:
            ref_clean = sum(1 for r in ref_pts.values()
                            if r.get('payload', 'passed') == 'passed' and r.get('boundary', 'passed') == 'passed')
            sub_parts.append(f'& {args.reference_label}: {ref_clean}/{len(ref_pts)} PASS (dotted triangles).')
        sub_txt = '  '.join(sub_parts)
    else:
        sub_txt = (
            f'DAM backend, {design} ({gx}×{gy} fabric, GRID_N={gn}, {bits}-bit lanes).  '
            f'{clean}/{total} points pass payload and boundary checks.  Internal (self) token loops only.'
        )
    fig.text(.058, 1 - .62 / h, sub_txt,
             fontsize=10.0 if has_overlay else 10.5, color=INK2)
    fig.text(.058, .34 / h,
             'Inclusive throughput = count / (last_cycle − first_cycle + 1).  Dashed coloured line is that port\'s achievable ceiling, derived from the mode\'s '
             'own flit counts:\na scalar reduction emits one tile per N inputs, a grouped reduction one per four chunks, and a repeat replays each stored tile four times. '
             'Where no ceiling is drawn it is 1.0.\nExternal token loops are out of scope (interconnect latency) and are not measured.',
             fontsize=8.5, color=MUTED, linespacing=1.6)

    png = args.out / 'selfloop-throughput.png'
    fig.savefig(png, dpi=190, facecolor=SURFACE)
    fig.savefig(args.out / 'selfloop-throughput.pdf', facecolor=SURFACE)

    export = {f'{m}/limit{l}/n{n}': r for (m, l, n), r in sorted(pts.items())}
    (args.out / 'selfloop-sweep.json').write_text(json.dumps(export, indent=2) + '\n')

    if args.summary_md is not None:
        md = format_markdown_summary(pts, topology, failures)
        with args.summary_md.open('a') as f:
            f.write(md)

    print(f'wrote {png}  ({clean}/{total} clean)')
    for f in failures:
        print('  CORRECTNESS FAILURE:', f)
    return 1 if failures else 0


if __name__ == '__main__':
    raise SystemExit(main())

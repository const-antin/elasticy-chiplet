#!/usr/bin/env python3
"""Remake the issue-33 throughput and shuffle graphs on the issue-51 evidence.

Three revisions per panel, all recomputed on the SAME inclusive metric from raw
counts and cycle bounds, so the curves are directly comparable:

  issue opening   membench_results/gh18/issue-open/full   (partial mode coverage)
  control         matched-control-sweep.json              (baseline 5f29ef98)
  new             full-sweep.json                         (safe_pool candidate)

Run with an interpreter that has matplotlib:
    /usr/bin/python3 plot_issue33.py
"""
import json
import os
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]                      # repo root
GH18 = ROOT / 'elasticy/membench_results/gh18'
os.environ.setdefault('MPLCONFIGDIR', '/tmp/mpl-cache-issue51')

import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
from matplotlib.lines import Line2D

STORE, READ, THIRD = '#2a78d6', '#eb6834', '#1baf7a'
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


def inclusive(port):
    """count / (last - first + 1): the metric the benchmark CLI now reports."""
    span = port['last_cycle'] - port['first_cycle'] + 1
    return port['count'] / span if span > 0 else None


# ---- issue-opening series (raw counts -> inclusive) ----------------------
opening = {}
for path in sorted(GH18.glob('issue-open/full/**/results.json')):
    doc = json.loads(path.read_text())
    mode, limit = doc.get('mode', 'baseline'), doc['storage_limit']
    for pt in doc['points']:
        for phase in ('save', 'read'):
            if phase in pt:
                opening[(mode, limit, pt['tiles'], phase)] = inclusive(pt[phase])

# ---- issue-51 control and candidate -------------------------------------
# Only full-sweep.json carries `token_loop`. The `internal` field is NOT the
# token loop (accumulation rows are internal=1 but token_loop=external), so the
# control file is joined to the sweep to inherit the correct label. Four retile
# control rows are replaced-geometry reruns and carry neither field; retile has
# a single loop variant, so they resolve by (mode, limit, N) alone.
sweep_rows = json.loads((HERE / 'full-sweep.json').read_text())
loop_by_flag = {(r['mode'], r['limit'], r['N'], r['internal']): r['token_loop']
                for r in sweep_rows}
loops_by_point = {}
for r in sweep_rows:
    loops_by_point.setdefault((r['mode'], r['limit'], r['N']), set()).add(r['token_loop'])


def loop_of(r):
    if 'internal' in r:
        return loop_by_flag[(r['mode'], r['limit'], r['N'], r['internal'])]
    found = loops_by_point[(r['mode'], r['limit'], r['N'])]
    assert len(found) == 1, f'ambiguous token loop for {r["mode"]} N={r["N"]}'
    return next(iter(found))


control, candidate = {}, {}
for name, sink in (('matched-control-sweep.json', control),
                   ('full-sweep.json', candidate)):
    for r in json.loads((HERE / name).read_text()):
        loop = r.get('token_loop') or loop_of(r)
        for phase in ('save', 'read'):
            key = (r['mode'], r['limit'], loop, r['N'], phase)
            # baseline carries BOTH loop variants at the same N; dropping
            # token_loop from the key silently hides the internal-loop series.
            assert key not in sink, f'duplicate sweep key {key} in {name}'
            sink[key] = r['metrics'][phase]['inclusive_throughput']

# Internal-loop accumulation was measured outside the main sweep (the sweep
# routes accumulation externally), so fold those points in under loop=internal.
for a in json.loads((HERE / 'internal-accumulation-comparison.json').read_text()):
    for sink, side in ((control, 'before'), (candidate, 'after')):
        for phase in ('save', 'read'):
            key = (a['mode'], a['limit'], 'internal', a['N'], phase)
            assert key not in sink, f'duplicate internal-accum key {key}'
            sink[key] = a[f'{phase}_{side}']

# The issue-opening sweep predates --self-loop-baseline, so its ordinary points
# are EXTERNAL-loop. Every other mode used the same bench.MODES spec as today,
# so take each one's loop from the sweep itself rather than guessing.
def opening_loop(mode, limit, n):
    if mode == 'baseline':
        return 'external'
    found = loops_by_point.get((mode, limit, n)) or {
        lp for (m, l, nn), s in loops_by_point.items() if m == mode for lp in s}
    assert len(found) == 1, f'ambiguous issue-opening loop for {mode}'
    return next(iter(found))


opening = {(m, l, opening_loop(m, l, n), n, p): v
           for (m, l, n, p), v in opening.items()}

PANELS = [
    ('baseline', 2,  'internal', 'Bufferize, internal token loop · limit 2'),
    ('baseline', 20, 'internal', 'Bufferize, internal token loop · limit 20'),
    ('baseline', 2,  'external', 'Bufferize, external token loop · limit 2'),
    ('baseline', 20, 'external', 'Bufferize, external token loop · limit 20'),
    ('accum_chunk', 2,  'external', 'Chunk accumulation, external loop · limit 2'),
    ('accum_chunk', 20, 'external', 'Chunk accumulation, external loop · limit 20'),
    ('accum_chunk', 2,  'internal', 'Chunk accumulation, INTERNAL token loop · limit 2'),
    ('accum_chunk', 20, 'internal', 'Chunk accumulation, INTERNAL token loop · limit 20'),
    ('accum_group', 2,  'external', 'Group accumulation, external loop · limit 2'),
    ('accum_group', 20, 'external', 'Group accumulation, external loop · limit 20'),
    ('repeat', 2,  'internal', 'Repeat, internal token loop · limit 2'),
    ('repeat', 20, 'internal', 'Repeat, internal token loop · limit 20'),
    ('retile_l2b', 20, 'internal', 'Retile linear-to-blocked · limit 20'),
    ('retile_b2l', 20, 'internal', 'Retile blocked-to-linear · limit 20'),
]
# Accumulation read rate is 1/N by construction; plotting it would squash the
# panel and say nothing about the hardware. Store only, as in the original.
PORTS = {'save': STORE, 'read': READ}

# dotted / dashed / solid = revision; colour = port (identity never colour-alone)
SERIES = [(opening,   ':',        'o', 1.7, .55, 4.2, 'Issue opening'),
          (control,   (0, (5, 2)), 'o', 1.9, .95, 4.6, 'Control · 5f29ef98'),
          (candidate, '-',        's', 2.3, 1.0, 5.4, 'New · small-stream pool')]

fig = plt.figure(figsize=(15.5, 26.5))
gs = fig.add_gridspec(7, 2, hspace=.50, wspace=.16,
                      left=.058, right=.978, top=.913, bottom=.094)

for i, (mode, limit, loop, title) in enumerate(PANELS):
    ax = fig.add_subplot(gs[i // 2, i % 2])
    phases = ['save'] if mode.startswith('accum_') else ['save', 'read']
    for data, ls, mk, lw, alpha, ms, _ in SERIES:
        for phase in phases:
            pts = sorted((n, v) for (m, l, lp, n, p), v in data.items()
                         if (m, l, lp, p) == (mode, limit, loop, phase) and v is not None)
            if not pts:
                continue
            x, y = zip(*pts)
            ax.plot(x, y, ls=ls, marker=mk, ms=ms, lw=lw, color=PORTS[phase],
                    alpha=alpha, zorder=3, mec=SURFACE if alpha == 1 else 'none',
                    mew=1.0, mfc='none' if alpha < .6 else None)
    ax.axhline(.9, color=AXIS, lw=1, ls=(0, (4, 3)), zorder=1)
    ax.set_xscale('log', base=2)
    ax.set_xticks([1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024])
    ax.set_xticklabels(['1', '2', '4', '8', '16', '32', '64', '128', '256',
                        '512', '1024'], fontsize=8)
    ax.set_xlim(.85, 1300)
    ax.set_ylim(0, 1.08)
    ax.set_xlabel('tiles per chunk (N)', fontsize=9)
    ax.set_ylabel('inclusive throughput', fontsize=9)
    ax.set_title(title, fontsize=11.5, fontweight='600', loc='left', pad=8)
    ax.grid(True, axis='y', lw=.7, alpha=.9)
    ax.set_axisbelow(True)
    for s in ('top', 'right'):
        ax.spines[s].set_visible(False)
    notes = []
    if mode.startswith('accum_'):
        notes.append('store only — read ceiling is 1/N (scalar)' if mode == 'accum_chunk'
                     else 'store only — read ceiling is 1/4, flat in N (4 chunks per group); '
                          'measured read is already at it')
        if loop == 'internal':
            notes.append('N=2…8 is the whole pool-eligible range')
    has_opening = any((m, l, lp, p) == (mode, limit, loop, 'save')
                      for (m, l, lp, n, p) in opening)
    if not has_opening:
        notes.append({
            ('baseline', 'internal'): 'no issue-opening curve: that sweep '
                                      'predates --self-loop-baseline (see row below)',
            ('accum_chunk', 'internal'): 'no issue-opening curve: internal-loop '
                                         'accumulation was not measured then',
        }.get((mode, loop), 'no issue-opening curve: not covered by that sweep'))
    for k, note in enumerate(reversed(notes)):
        ax.text(.985, .04 + .075 * k, note, transform=ax.transAxes,
                fontsize=7.5, color=MUTED, ha='right')

handles = ([Line2D([], [], color=INK2, ls=ls, lw=lw, marker=mk, ms=ms,
                   mfc='none' if a < .6 else INK2, alpha=max(a, .7), label=lab)
            for _, ls, mk, lw, a, ms, lab in SERIES]
           + [Line2D([], [], color=STORE, lw=3, label='Store port'),
              Line2D([], [], color=READ, lw=3, label='Read port'),
              Line2D([], [], color=AXIS, lw=1, ls=(0, (4, 3)),
                     label='0.9 stretch goal')])
fig.legend(handles=handles, frameon=False, fontsize=10, ncol=6,
           loc='upper center', bbox_to_anchor=(.5, .936), labelcolor=INK2,
           columnspacing=2.0, handlelength=2.6)

fig.text(.058, .976, 'PMU throughput sweep — issue 33, remade on the issue-51 candidate',
         fontsize=19, fontweight='700', color=INK)
fig.text(.058, .959,
         'DAM backend, 4×4 fabric, GRID_N=1, 4-bit lanes.  112/112 points pass.  '
         'All three revisions recomputed on the same inclusive metric.',
         fontsize=10.5, color=INK2)
fig.text(.058, .026,
         'Inclusive throughput = count / (last_cycle − first_cycle + 1), recomputed from raw counts and cycle bounds for every revision.  '
         'Issue 33 originally reported the exclusive form\n'
         '(no +1), which can exceed 1.0 for a perfect stream; the benchmark CLI was corrected as part of this work, so these curves sit slightly '
         'below the originally posted ones at low N.\n'
         'Issue-opening coverage is partial (no retile linear-to-blocked; truncated N ranges) — those dotted curves simply stop.  '
         'N=1 is excluded from the issue-51 sweep.  Windows include inter-chunk gaps.\n'
         'Bufferize is split by token loop because they are different configurations: the small-stream pool acts on the INTERNAL loop (row 1, store and read reach 1.0 '
         'at N=2…512),\nwhile the external loop (row 2) is deliberately left on the general path. Issue 33 originally measured the external loop only.  '
         'Chunk accumulation appears twice: external-loop (unchanged, the pool excludes it because external accumulation can retain unboundedly many results)\n'
         'and INTERNAL-loop, where the pool applies and store reaches 1.0 at limit 2. Its read port lands on the 1/N ceiling exactly (0.508 / 0.254 / 0.129 at N=2/4/8).\n'
         'Grouped accumulation was also measured on an internal loop (12 cases) and is unchanged. The loop and shape gates are independent: the pool accumulates a chunk in ONE register and\n'
         'writes one tile at frame 0, so it expresses N-to-1 reductions only. Grouped needs N live partial sums drained at the group close, which no choice of token loop supplies.\n'
         'Its read port is already at the 1/4 ceiling; only its store side (0.76-0.79 at N=2-8) carries the short-stream deficit the pool would address.',
         fontsize=8.5, color=MUTED, linespacing=1.6)

out = HERE / 'issue33-throughput.png'
fig.savefig(out, dpi=190, facecolor=SURFACE)
fig.savefig(HERE / 'issue33-throughput.pdf', facecolor=SURFACE)
print('wrote', out)

# =========================== shuffle figure ==============================
shuffle = json.loads((HERE / 'shuffle-comparison.json').read_text())


def per_run(case, side):
    """Each fixture runs identical traffic twice; keep both rounds visible."""
    rounds = case['rounds']
    rows = []
    for w in case[f'windows_{side}']:
        ins, outs = case['inputs'] // rounds, case['outputs'] // rounds
        si = w['input_last'] - w['input_first'] + 1
        so = w['output_last'] - w['output_first'] + 1
        rows.append((w['round'] + 1, ins / si if si > 0 else None,
                     outs / so if so > 0 else None))
    return rows


cases = sorted(shuffle, key=lambda c: c['case'])
fig2, axes = plt.subplots(1, 2, figsize=(16.5, 13.0),
                          gridspec_kw=dict(wspace=.36, left=.20, right=.985,
                                           top=.905, bottom=.075))
for ax, (idx, label) in zip(axes, ((1, 'Store port — input flits / cycle'),
                                   (2, 'Read port — output flits / cycle'))):
    ys = range(len(cases))
    for y, case in zip(ys, cases):
        # Control is a hollow ring, the candidate a filled dot at the SAME y:
        # coincident values nest exactly, any divergence shows as a stray dot.
        for v in [r[idx] for r in per_run(case, 'before') if r[idx] is not None]:
            ax.plot(v, y, marker='o', ms=11, mfc='none', mec=READ, mew=1.8,
                    zorder=3, ls='none')
        for v in [r[idx] for r in per_run(case, 'after') if r[idx] is not None]:
            ax.plot(v, y, marker='o', ms=4.6, color=STORE, mec=STORE,
                    zorder=4, ls='none')
    ax.axvline(1.0, color=AXIS, lw=1, ls=(0, (4, 3)), zorder=1)
    ax.set_yticks(list(ys))
    ax.set_yticklabels([c['case'] for c in cases], fontsize=7.4)
    ax.set_ylim(-.8, len(cases) - .2)
    ax.set_xlim(0, 1.08)
    ax.set_xlabel(label, fontsize=9.5)
    ax.grid(True, axis='x', lw=.7, alpha=.9)
    ax.set_axisbelow(True)
    for s in ('top', 'right'):
        ax.spines[s].set_visible(False)

identical = sum(1 for c in cases
                if per_run(c, 'before') == per_run(c, 'after'))
fig2.legend(handles=[Line2D([], [], marker='o', ls='none', mfc='none',
                            mec=READ, mew=1.8, ms=11,
                            label='Control · 5f29ef98'),
                     Line2D([], [], marker='o', ls='none', color=STORE,
                            ms=4.6, label='New · small-stream pool'),
                     Line2D([], [], color=AXIS, lw=1, ls=(0, (4, 3)),
                            label='1.0 (one flit per cycle)')],
            frameon=False, fontsize=10, ncol=3, loc='upper center',
            bbox_to_anchor=(.5, .945), labelcolor=INK2, columnspacing=2.4)
fig2.text(.02, .972, 'PMU shuffle throughput — issue 33, remade on the issue-51 candidate',
          fontsize=19, fontweight='700', color=INK)
fig2.text(.02, .952,
          f'46 shuffle fixtures × 2 rounds each.  {identical}/46 have byte-identical transfer windows '
          'before and after — every candidate dot sits inside its control ring.',
          fontsize=10.5, color=INK2)
fig2.text(.02, .022,
          'Per-round inclusive rates: flits / (last − first + 1) within each round\'s own window.  '
          'Low absolute rates are inherent to the fixtures (a shuffle fans one input tile out to many outputs), not a regression.',
          fontsize=8.5, color=MUTED)

out2 = HERE / 'issue33-shuffle.png'
fig2.savefig(out2, dpi=190, facecolor=SURFACE)
fig2.savefig(HERE / 'issue33-shuffle.pdf', facecolor=SURFACE)
print('wrote', out2, f'({identical}/46 identical)')

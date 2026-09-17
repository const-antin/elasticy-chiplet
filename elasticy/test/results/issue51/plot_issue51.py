#!/usr/bin/env python3
"""Rebuild the issue-51 summary figure from the archived qualification evidence.

Reads only files in this directory. Run with an interpreter that has matplotlib:
    /usr/bin/python3 plot_issue51.py
"""
import csv
import json
import os
from pathlib import Path

HERE = Path(__file__).resolve().parent
os.environ.setdefault('MPLCONFIGDIR', '/tmp/mpl-cache-issue51')

import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
from matplotlib.lines import Line2D
from matplotlib.patches import Patch

# Validated palette (dataviz reference instance, light surface #fcfcfb).
AFTER, BEFORE, THIRD = '#2a78d6', '#eb6834', '#1baf7a'
FASTER, SLOWER = '#2a78d6', '#e34948'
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

sweep = json.loads((HERE / 'full-sweep.json').read_text())
control = json.loads((HERE / 'matched-control-sweep.json').read_text())
accum = json.loads((HERE / 'internal-accumulation-comparison.json').read_text())
flash = json.loads((HERE / 'flash-comparison.json').read_text())
rows = list(csv.DictReader((HERE / 'throughput-comparison.csv').open()))

POOL_MAX = 8  # FRAMES_PER_SET: the pool engages only for hints 2..8


def curve(mode, loop, limit, field):
    out = []
    for r in rows:
        if r['mode'] == mode and r['token_loop'] == loop and r['limit'] == str(limit):
            out.append((int(r['N']), float(r[field])))
    return zip(*sorted(out))


def style(ax, title, sub=None, ylab=None):
    ax.set_title(title, fontsize=12, fontweight='600', loc='left',
                 pad=30 if sub else 10)
    if sub:
        ax.text(0, 1.022, sub, transform=ax.transAxes, fontsize=9, color=MUTED)
    if ylab:
        ax.set_ylabel(ylab, fontsize=9.5)
    ax.grid(True, axis='y', lw=.7, alpha=.9)
    ax.set_axisbelow(True)
    for s in ('top', 'right'):
        ax.spines[s].set_visible(False)


def logx(ax):
    ax.set_xscale('log', base=2)
    ax.set_xticks([2, 4, 8, 16, 32, 64, 128, 256, 512, 1024])
    ax.set_xticklabels(['2', '4', '8', '16', '32', '64', '128', '256', '512', '1024'],
                       fontsize=8.5)
    ax.set_xlabel('stream length N (tiles per chunk)', fontsize=9.5)


def pool_band(ax, y=.885):
    """Shade the pool-eligible span; y is placed per panel to dodge the curves."""
    ax.axvspan(1.7, POOL_MAX * 1.18, color=THIRD, alpha=.07, zorder=0, lw=0)
    ax.text(3.6, y, 'pool eligible', fontsize=8, color=THIRD,
            ha='center', va='top', fontweight='600',
            transform=ax.get_xaxis_transform())


fig = plt.figure(figsize=(15.5, 16.4))
gs = fig.add_gridspec(3, 2, hspace=.40, wspace=.19,
                      left=.062, right=.975, top=.905, bottom=.062)

# ---- A & B: ordinary, internal token loop -------------------------------
for col, limit in enumerate((2, 20)):
    ax = fig.add_subplot(gs[0, col])
    pool_band(ax, y=.885 if limit == 2 else .62)
    for field, ls, mk, lab in (('save_before', ':', 'o', 'store · control'),
                               ('read_before', ':', 's', 'read · control')):
        x, y = curve('baseline', 'internal', limit, field)
        ax.plot(x, y, ls=ls, marker=mk, ms=5, lw=2, color=BEFORE, alpha=.85,
                label=lab, zorder=3)
    for field, ls, mk, lab in (('save_after', '-', 'o', 'store · new'),
                               ('read_after', '-', 's', 'read · new')):
        x, y = curve('baseline', 'internal', limit, field)
        ax.plot(x, y, ls=ls, marker=mk, ms=5.5, lw=2.2, color=AFTER,
                label=lab, zorder=4, mec=SURFACE, mew=1.1)
    logx(ax)
    ax.set_ylim(0, 1.09)
    ax.axhline(1.0, color=AXIS, lw=1, ls=(0, (4, 3)), zorder=1)
    style(ax, f'{"A" if col == 0 else "B"}. Ordinary buffering, internal token loop — storage limit {limit}',
          'flat 1.0 across N=2…512' if limit == 2
          else 'reservation startup cost keeps N=2 at 0.901',
          'port throughput (tiles / cycle)')
    ax.legend(frameon=False, fontsize=8.5, ncol=2, loc='lower left',
              bbox_to_anchor=(.02, .04), labelcolor=INK2,
              columnspacing=1.4, handlelength=2.2)
    if limit == 2:
        ax.annotate('1.000', (2, 1.0), textcoords='offset points', xytext=(2, 9),
                    fontsize=8.5, color=AFTER, fontweight='600')
        ax.annotate('0.667', (2, .667), textcoords='offset points', xytext=(2, -15),
                    fontsize=8.5, color=BEFORE, fontweight='600')
    else:
        ax.annotate('0.901', (2, .901), textcoords='offset points', xytext=(3, 8),
                    fontsize=8.5, color=AFTER, fontweight='600')
    ax.annotate('spilling-bound\n(neither mechanism helps)', (1024, .45),
                textcoords='offset points', xytext=(-26, 46), fontsize=8,
                color=MUTED, ha='right', linespacing=1.4,
                arrowprops=dict(arrowstyle='-', color=MUTED, lw=.8))

# ---- C: mechanism decomposition -----------------------------------------
ctl = {(r['mode'], r['N'], r['limit']): r for r in control}
ax = fig.add_subplot(gs[1, 0])
ns, saved, hints = [], [], []
for r in sorted([x for x in sweep if x['mode'] == 'baseline'
                 and x.get('token_loop') == 'internal' and x['limit'] == 2],
                key=lambda x: x['N']):
    b = ctl.get((r['mode'], r['N'], r['limit']))
    sa, sb = r['metrics']['save'], b['metrics']['save']
    wa = sa['last_cycle'] - sa['first_cycle'] + 1
    wb = sb['last_cycle'] - sb['first_cycle'] + 1
    if r['N'] == 1024:
        continue  # spilling regime: a different bottleneck, not these mechanisms
    ns.append(r['N']); saved.append(wb - wa); hints.append(r['hint'])
pos = range(len(ns))
cols = [THIRD if h <= POOL_MAX else AFTER for h in hints]
bars = ax.bar(pos, saved, color=cols, width=.64, zorder=3)
for p, v in zip(pos, saved):
    ax.text(p, v + 3, str(v), ha='center', fontsize=9, color=INK2, fontweight='600')
ax.set_xticks(list(pos))
ax.set_xticklabels([str(n) for n in ns], fontsize=8.5)
ax.set_xlabel('stream length N (tiles per chunk)', fontsize=9.5)
ax.set_ylim(0, max(saved) * 1.22)
style(ax, 'C. Why it improved: two separate mechanisms',
      'stall cycles removed from the store window — the pool only touches N ≤ 8 '
      '(N=1024 omitted: spilling-bound)',
      'bubble cycles eliminated')
ax.set_ylim(0, max(saved) * 1.42)
ax.legend(handles=[Patch(fc=THIRD, label='small-stream pool (size_hint 2–8)'),
                   Patch(fc=AFTER, label='conflict_free scheduling fix (all N)')],
          frameon=False, fontsize=9, loc='upper right',
          bbox_to_anchor=(.99, .99), labelcolor=INK2)

# ---- D: internal-loop accumulation --------------------------------------
ax = fig.add_subplot(gs[1, 1])
pts = sorted([a for a in accum if a['mode'] == 'accum_chunk' and a['limit'] == 2],
             key=lambda x: x['N'])
idx = range(len(pts))
w = .30
ax.bar([i - w / 2 for i in idx], [p['save_before'] for p in pts], w,
       color=BEFORE, label='store · control', zorder=3)
ax.bar([i + w / 2 for i in idx], [p['save_after'] for p in pts], w,
       color=AFTER, label='store · new', zorder=3)
for i, p in enumerate(pts):
    ax.text(i + w / 2, p['save_after'] + .022, f"{p['save_after']:.3f}",
            ha='center', fontsize=8.5, color=AFTER, fontweight='600')
    ax.text(i - w / 2, p['save_before'] + .022, f"{p['save_before']:.3f}",
            ha='center', fontsize=8.5, color=BEFORE)
    ax.plot([i - .50, i - .12], [1 / p['N']] * 2, color=MUTED, lw=1.5,
            ls=(0, (3, 2)), zorder=4)
    ax.plot(i - .31, p['read_after'], marker='D', ms=8, color=THIRD, zorder=6,
            mec=SURFACE, mew=1.3)
    ax.text(i - .31, p['read_after'] + .062, f"{p['read_after']:.3f}",
            fontsize=8.5, color=THIRD, fontweight='600', ha='center')
ax.set_xticks(list(idx))
ax.set_xticklabels([f'N={p["N"]}' for p in pts], fontsize=9)
ax.set_ylim(0, 1.34)
style(ax, 'D. Scalar accumulation, internal token loop — storage limit 2',
      'store reaches 1.0; read lands exactly on its 1/N reduction ceiling',
      'port throughput (tiles / cycle)')
ax.legend(handles=[Patch(fc=BEFORE, label='store · control'),
                   Patch(fc=AFTER, label='store · new'),
                   Line2D([], [], marker='D', ls='none', color=THIRD,
                          label='read · new'),
                   Line2D([], [], ls=(0, (3, 2)), color=MUTED,
                          label='read ceiling = 1/N')],
          frameon=False, fontsize=8.5, loc='upper left',
          bbox_to_anchor=(.005, 1.0), ncol=2, labelcolor=INK2,
          columnspacing=1.2, handlelength=1.9)

# ---- E: repeat read throughput ------------------------------------------
ax = fig.add_subplot(gs[2, 0])
pool_band(ax)
x, y = curve('repeat', 'internal', 2, 'read_before')
ax.plot(x, y, ':', marker='s', ms=5, lw=2, color=BEFORE, alpha=.85,
        label='read · control', zorder=3)
x, y = curve('repeat', 'internal', 2, 'read_after')
ax.plot(x, y, '-', marker='s', ms=5.5, lw=2.2, color=AFTER, label='read · new',
        zorder=4, mec=SURFACE, mew=1.1)
logx(ax)
ax.set_ylim(0, 1.09)
ax.axhline(1.0, color=AXIS, lw=1, ls=(0, (4, 3)), zorder=1)
style(ax, 'E. Repeat mode, internal token loop — storage limit 2',
      'read reaches 1.0 at N=2/4/8; store stays bounded by the repeat factor',
      'read throughput (tiles / cycle)')
ax.annotate('1.000', (2, 1.0), textcoords='offset points', xytext=(2, 9),
            fontsize=8.5, color=AFTER, fontweight='600')
ax.annotate('0.731', (2, .731), textcoords='offset points', xytext=(2, -15),
            fontsize=8.5, color=BEFORE, fontweight='600')
ax.annotate('spilling', (512, .457), textcoords='offset points', xytext=(0, -20),
            fontsize=8, color=MUTED, ha='center')
ax.legend(frameon=False, fontsize=8.5, loc='lower left',
          bbox_to_anchor=(.02, .04), labelcolor=INK2, handlelength=2.2)

# ---- F: flash decode -----------------------------------------------------
ax = fig.add_subplot(gs[2, 1])
fl = sorted(flash, key=lambda x: x['cycle_ratio'])
pct = [(x['cycle_ratio'] - 1) * 100 for x in fl]
cols = [MUTED if abs(p) < .005 else (SLOWER if p > 0 else FASTER) for p in pct]
ypos = range(len(fl))
ax.barh(list(ypos), pct, color=cols, height=.66, zorder=3)
ax.axvline(0, color=AXIS, lw=1.1, zorder=2)
for i, (p, c) in enumerate(zip(pct, fl)):
    off = 4 if p >= 0 else -4
    tie = abs(p) < .005
    ax.text(p + off * .012, i, 'no change' if tie else f'{p:+.2f}%', va='center',
            ha='left' if p >= 0 else 'right', fontsize=8,
            color=MUTED if tie else (SLOWER if p > 0 else FASTER),
            fontweight='600')
ax.set_yticks(list(ypos))
ax.set_yticklabels([x['case'] for x in fl], fontsize=8.5)
ax.set_xlim(-.55, 1.15)
ax.set_xlabel('cycle change vs matched control (%)', fontsize=9.5)
ax.grid(True, axis='x', lw=.7, alpha=.9)
ax.grid(False, axis='y')
style(ax, 'F. Flash decode regression — 18/18 pass',
      'all boundary-transfer counts identical; worst case s4_naive +0.82%')
ax.legend(handles=[Patch(fc=FASTER, label='faster than control'),
                   Patch(fc=MUTED, label='identical'),
                   Patch(fc=SLOWER, label='slower than control')],
          frameon=False, fontsize=8.5, loc='lower right',
          bbox_to_anchor=(1.0, .02), labelcolor=INK2)

# ---- titles / footer -----------------------------------------------------
fig.text(.062, .970, 'PMU short-stream qualification — issue 51 / PR 55',
         fontsize=19, fontweight='700', color=INK)
fig.text(.062, .949,
         'DAM backend, 4×4 fabric, GRID_N=1, 4-bit lanes.  '
         '112 full-fabric points, 46 shuffle cases, 18 flash configurations — 0 failures.  '
         'Baseline 5f29ef98.',
         fontsize=10.5, color=INK2)
fig.text(.062, .020,
         'Throughput is inclusive: count / (last_cycle − first_cycle + 1).  '
         'Not covered by either mechanism and unchanged: external token loops, '
         'grouped accumulation, both retile directions, and spilling streams (N=1024).',
         fontsize=8.5, color=MUTED)

out = HERE / 'issue51-summary.png'
fig.savefig(out, dpi=200, facecolor=SURFACE)
fig.savefig(HERE / 'issue51-summary.pdf', facecolor=SURFACE)
print('wrote', out)

#!/usr/bin/env python3
"""Replot audited fixed-workload chiplet scaling; no new simulations required."""
import argparse
import json
from pathlib import Path
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
from matplotlib.ticker import PercentFormatter


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--data', type=Path, required=True)
    p.add_argument('--output', type=Path, required=True)
    a = p.parse_args()
    data = json.loads(a.data.read_text())
    points = [r for r in data['points'] if r['series'] == 'bandwidth']
    assert len(points) == 12
    a.output.mkdir(parents=True, exist_ok=True)
    plt.rcParams.update({'font.family': 'DejaVu Sans', 'font.size': 11,
                         'axes.spines.top': False, 'axes.spines.right': False})
    fig, (speed, attainment) = plt.subplots(1, 2, figsize=(13, 6.5))
    colors = ['#0f766e', '#2563eb', '#d97706', '#9333ea']
    rows = []
    for bw, color in zip([1, .5, .25, .128], colors):
        group = sorted([r for r in points if r['bandwidth'] == bw], key=lambda r: r['grid'])
        assert [r['grid'] for r in group] == [2, 4, 8]
        n = [r['grid']**2 for r in group]
        cycles = [r['cycles'] for r in group]
        gains = [cycles[0] / c for c in cycles]
        useful = [r['useful_bf16_read_efficiency'] for r in group]
        speed.plot(n, gains, '-o', color=color, lw=2.3, label=f'{bw:g} tile/cycle/side')
        attainment.plot(n, useful, '-o', color=color, lw=2.3)
        for i, r in enumerate(group):
            rows.append(dict(chiplets=n[i], grid=r['grid'], inter_chiplet_bandwidth=bw,
                             cycles=cycles[i], speedup_vs_4_chiplets=gains[i],
                             scaling_efficiency_vs_4_chiplets=gains[i]/(n[i]/4),
                             useful_bf16_roofline_attainment=useful[i],
                             incremental_speedup=None if i == 0 else cycles[i-1]/cycles[i],
                             incremental_scaling_efficiency=None if i == 0 else cycles[i-1]/cycles[i]/4))
        if bw != .5:  # Nearly coincident with BW=1; avoid overlapping labels.
            offset = 8 if bw == 1 else (-5 if bw == .25 else 0)
            speed.annotate(f'{gains[-1]:.2f}×', (64, gains[-1]), xytext=(8, offset),
                           textcoords='offset points', color=color, va='center', fontsize=10)
    speed.plot([4, 16, 64], [1, 4, 16], '--', color='#64748b', lw=1.5, label='Ideal linear scaling')
    speed.set(title='Latency speedup', ylabel='Speedup versus 4 chiplets at the same link bandwidth', ylim=(0,17))
    speed.legend(loc='upper left', frameon=False, fontsize=9)
    attainment.axhline(1, ls='--', color='#64748b', lw=1.5)
    attainment.set(title='Useful memory-roofline attainment', ylabel='Ideal BF16 useful-read cycles / measured cycles', ylim=(0,1.05))
    attainment.yaxis.set_major_formatter(PercentFormatter(1))
    for ax in (speed, attainment):
        ax.set_xscale('log', base=2)
        ax.set_xlim(3.5, 89)
        ax.set_xticks([4, 16, 64], ['4\n2×2', '16\n4×4', '64\n8×8'])
        ax.set_xlabel('Number of chiplets (log scale)')
        ax.grid(axis='y', alpha=.18)
    fig.suptitle('More chiplets still reduce latency — with diminishing returns', x=.06, ha='left', fontsize=18)
    fig.text(.06,.90,'Fixed workload · BS=1 · ISL=131,072 · one GPT-OSS full-attention layer', color='#475569')
    fig.text(.06,.025,'Local memory: 1 tile/cycle/chiplet; cross-chiplet hop latency: 1 cycle. Curves vary inter-chiplet bandwidth.\n'
             'Regular-PMU BSV synthetic-payload timing; BF16-equivalent useful bytes exclude padding/metadata and writes.\n'
             'Execution cycles include gaps, exclude configuration. Lines connect measured configurations; no extrapolation.', fontsize=9,color='#475569')
    fig.tight_layout(rect=(.01,.14,1,.88))
    for ext in ('png','svg','pdf'):
        fig.savefig(a.output/f'chiplet-scaling.{ext}',dpi=180)
    (a.output/'scaling-data.json').write_text(json.dumps({'source':str(a.data),'points':rows},indent=2)+'\n')
    for bw in (1,.5,.25,.128):
        r=[r for r in rows if r['inter_chiplet_bandwidth']==bw]
        print(f"BW={bw:g}: 4→16 {r[1]['incremental_speedup']:.3f}x; 16→64 {r[2]['incremental_speedup']:.3f}x; 4→64 {r[2]['speedup_vs_4_chiplets']:.3f}x; efficiency {r[2]['scaling_efficiency_vs_4_chiplets']:.2%}")


if __name__ == '__main__':
    main()

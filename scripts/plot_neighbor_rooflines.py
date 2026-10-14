#!/usr/bin/env python3
"""Plot completed neighbor sweep data with explicit BF16 and port denominators."""
import argparse
import json
from pathlib import Path

import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
from matplotlib.lines import Line2D
from matplotlib.ticker import PercentFormatter
from gpt_oss_layer_memory import MODELS, analyze


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--summary', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    summary = json.loads(args.summary.read_text())
    assert summary['complete'] and summary['passed'] == summary['required'] == 17
    model = next(m for m in MODELS if m.name == 'gpt_oss_120b_full')
    analytical = analyze(model, summary['context'], 'bf16')
    # Compare reads with reads; boundary output and current-KV writes are excluded.
    useful_bytes = (analytical['weight_reads_total_bytes'] +
                    analytical['historical_kv_read_bytes'] + analytical['input_read_bytes'])
    rows = []
    for row in summary['points']:
        assert row['status'] == 'passed'
        chips = row['grid'] ** 2
        cycles = row['execution_cycles']
        ports = row['total_external_read_beats'] / (cycles * chips)
        assert abs(ports - row['memory_roofline_utilization']) < 1e-12
        rows.append(dict(series=row['series'], grid=row['grid'],
                         bandwidth=row['credits'] / row['period'],
                         latency=row['fifo_latency'], cycles=cycles,
                         read_port_utilization=ports,
                         useful_bf16_read_efficiency=useful_bytes / (512 * chips * cycles)))
    args.output.mkdir(parents=True, exist_ok=True)
    (args.output / 'roofline-data.json').write_text(json.dumps(dict(
        scope='Single full-attention GPT-OSS layer, BS1, ISL131072; synthetic-payload BSV timing',
        local_memory_bf16_equivalent_bytes_per_chiplet_cycle=512,
        useful_read_bytes=useful_bytes,
        useful_read_definition='Unpadded BF16 weights + historical KV + layer input, read once; excludes writes',
        port_definition='All accepted external read requests / (cycles * chiplets); includes padding and metadata',
        bandwidth_axis='Inter-chiplet bandwidth per directed side; local memory bandwidth is constant',
        points=rows), indent=2) + '\n')
    plt.rcParams.update({'font.family': 'DejaVu Sans', 'font.size': 11,
                         'axes.spines.top': False, 'axes.spines.right': False})
    colors = {2: '#2563eb', 4: '#d97706', 8: '#0f766e'}
    footer = ('BS=1 · ISL=131,072 · one full-attention layer · regular-PMU BSV synthetic-payload timing\n'
              'Local memory fixed: 1 tile/cycle/chiplet (512 B BF16 equivalent). Includes execution gaps; excludes configuration.')
    for series, name in [('bandwidth', 'roofline-bandwidth'), ('pipelined_latency', 'roofline-hop-latency')]:
        fig, ax = plt.subplots(figsize=(10, 6.4))
        groups = (2, 4, 8) if series == 'bandwidth' else (8,)
        key = 'bandwidth' if series == 'bandwidth' else 'latency'
        for grid in groups:
            subset = sorted([r for r in rows if r['series'] == series and r['grid'] == grid], key=lambda r: r[key])
            # Equal-spaced categorical settings, not a misleading linear numeric scale.
            x = list(range(len(subset)))
            for metric, style, marker in [('read_port_utilization', '-', 'o'),
                                           ('useful_bf16_read_efficiency', '--', 's')]:
                y = [r[metric] for r in subset]
                ax.plot(x, y, style, marker=marker, color=colors[grid], lw=2.3, ms=6)
                if metric == 'read_port_utilization':
                    for xi, yi in zip(x, y):
                        ax.annotate(f'{yi:.2%}', (xi, yi), xytext=(0, 10),
                                    textcoords='offset points', ha='center', color=colors[grid], fontsize=10)
            ax.set_xticks(x, [f'{r[key]:g}' for r in subset])
        ax.set_ylim(0, 1.04)
        ax.yaxis.set_major_formatter(PercentFormatter(1))
        ax.set_ylabel('Fraction of aggregate local-memory read roofline')
        ax.grid(axis='y', alpha=.18)
        handles = [Line2D([0], [0], color=colors[g], lw=3, label=f'{g}×{g} chiplets') for g in groups]
        handles += [Line2D([0], [0], color='#334155', lw=2, marker='o', label='Measured read-port utilization'),
                    Line2D([0], [0], color='#334155', lw=2, ls='--', marker='s', label='Ideal BF16 useful-read efficiency')]
        ax.legend(handles=handles, loc='lower left', frameon=False, fontsize=10)
        if series == 'bandwidth':
            ax.set_title('Memory utilization versus inter-chiplet bandwidth', loc='left', fontsize=17, pad=24)
            ax.set_xlabel('Inter-chiplet bandwidth (tiles/cycle per directed NSEW side)')
            subtitle = 'Hop latency: 1 cycle · shared demand-based side credits'
        else:
            ax.set_title('8×8 memory utilization versus hop latency', loc='left', fontsize=17, pad=24)
            ax.set_xlabel('Cross-chiplet hop latency (cycles)')
            subtitle = 'Inter-chiplet BW: 1 tile/cycle/side · fully pipelined · identical buffers and credits for all points'
        ax.text(0, 1.015, subtitle, transform=ax.transAxes, fontsize=9, color='#475569')
        fig.text(.08, .025, footer, fontsize=9, color='#475569')
        fig.tight_layout(rect=(0, .11, 1, 1))
        for ext in ('png', 'svg', 'pdf'):
            fig.savefig(args.output / f'{name}.{ext}', dpi=180)
        plt.close(fig)


if __name__ == '__main__':
    main()

#!/usr/bin/env python3
"""Plot the BW1 time series for all three chiplet grids from audited binned traces."""
import argparse
import json
from pathlib import Path
import numpy as np
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
from matplotlib.patches import Patch
from matplotlib.ticker import FuncFormatter


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--data-dir',type=Path,required=True)
    a = p.parse_args()
    data = [json.loads((a.data_dir/f'g{g}-bw1-timeline.json').read_text()) for g in [2,4,8]]
    assert [d['chiplets'] for d in data] == [4,16,64]
    for d in data:
        assert d['execution_cycles'] > 0
        assert sum(map(sum, d['phase_read_counts'])) == d['total_reads']
        assert abs(d['mean_utilization'] - d['total_reads'] / (d['execution_cycles'] * d['chiplets'])) < 1e-12
    colors = ['#5975ba','#8aacc8','#168b99','#935bb0','#d99b30','#ca5d43','#78797b','#cccccc']
    plt.rcParams.update({'font.family':'DejaVu Sans','font.size':11,
                        'axes.spines.top':False,'axes.spines.right':False})
    maximum = max((np.array(d['phase_read_counts']).sum(axis=0)/np.diff(d['bins'])/d['chiplets']*100).max() for d in data)
    ymax = max(105, np.ceil(maximum/10)*10)
    active = [i for i in range(len(colors)) if any(sum(d['phase_read_counts'][i]) for d in data)]
    legend = [Patch(color=colors[i], label=data[0]['phases'][i]) for i in active]
    def draw(ax,d):
        edges = np.array(d['bins'])
        rates = np.array(d['phase_read_counts'])/np.diff(edges)/d['chiplets']*100
        bottom = np.zeros(len(edges)-1)
        for i,rate in enumerate(rates):
            ax.stairs(bottom+rate,edges,baseline=bottom,fill=True,color=colors[i])
            bottom += rate
        avg = 100*d['mean_utilization']
        ax.axhline(100,color='#334155',ls=':',lw=1)
        ax.axhline(avg,color='#172b3a',ls='--',lw=1.3)
        g = int(d['chiplets']**.5)
        ax.set_title(f'{g}×{g} chiplets  |  {d["execution_cycles"]:,} cycles  |  mean {avg:.2f}%  |  100% = {d["chiplets"]} reads/cycle',loc='left',fontsize=12,pad=10)
        ax.set(xlim=(0,d['execution_cycles']),ylim=(0,ymax),ylabel='Read utilization (%)')
        ax.xaxis.set_major_formatter(FuncFormatter(lambda x,_:f'{x/1000:g}k'))
        ax.grid(axis='y',alpha=.18)
        ax.set_xlabel('Cycles after execution start')
    fig, axes = plt.subplots(3,1,figsize=(13,10.5))
    for ax,d in zip(axes,data):draw(ax,d)
    fig.suptitle('Memory bandwidth over time · inter-chiplet BW = 1',x=.08,ha='left',fontsize=19,y=.98)
    fig.text(.08,.94,'BS=1 · ISL=131,072 · full-attention GPT-OSS layer · local memory: 1 tile/cycle/chiplet · hop latency: 1 cycle',fontsize=10,color='#475569')
    fig.legend(handles=legend,loc='upper left',bbox_to_anchor=(.075,.92),ncol=3,frameon=False,fontsize=10)
    fig.text(.08,.018,'256-cycle bins; same utilization scale, different time spans. Dashed line: full-execution mean.\n'
             'Colors identify the phase owning each read; prefetch can precede computation. Includes padding and metadata; excludes writes/configuration.\n'
             'Synthetic-payload BSV request timing. Attention-temporary spill/reload: zero. Trace totals match the audited sweep.',fontsize=9,color='#475569')
    fig.tight_layout(rect=(.015,.095,1,.835),h_pad=1.5)
    for ext in ['png','svg','pdf']:fig.savefig(a.data_dir/f'bw1-grid-mbu.{ext}',dpi=180)
    plt.close(fig)
    for g,d in zip([2,4,8],data):
        fig,ax = plt.subplots(figsize=(12,4.6))
        draw(ax,d)
        fig.legend(handles=legend,loc='lower center',ncol=3,frameon=False,fontsize=9)
        fig.tight_layout(rect=(0,.14,1,1))
        fig.savefig(a.data_dir/f'g{g}-bw1-mbu.png',dpi=180)
        plt.close(fig)
    print(f'Created three timelines; common y range 0–{ymax:g}%. Peak binned utilization {maximum:.2f}%.')


if __name__ == '__main__':
    main()

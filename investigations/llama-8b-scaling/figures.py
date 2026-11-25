import csv
import json
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np


def plot(records, timeline_paths, D):
    D.mkdir(parents=True, exist_ok=True)
    (D / "results.json").write_text(json.dumps(records, indent=2) + "\n")
    with (D / "results.csv").open("w", newline="") as stream:
        writer = csv.DictWriter(stream, fieldnames=records[0])
        writer.writeheader()
        writer.writerows(records)
    plt.rcParams.update({'font.family':'DejaVu Sans','font.size':10,'svg.fonttype':'none',
                         'axes.spines.top':False,'axes.spines.right':False,'axes.axisbelow':True})
    fig, axes = plt.subplots(1, 2, figsize=(12, 5.4))
    fig.subplots_adjust(left=.075, right=.97, bottom=.19, top=.69, wspace=.27)
    fig.text(.065,.94,'Out-of-context scaling of a Llama 3-8B layer',fontsize=19,weight='bold')
    fig.text(.065,.869,'with hop latency = 1 ns from 16 to 512 chiplets',fontsize=16)
    fig.text(.065,.793,'BS1  ·  8,192 context positions  ·  1 ns denotes one logical FIFO hop at an assumed 1 GHz; physical NoC routing is excluded.',fontsize=9,color='#404b54')
    x = [r['chiplets'] for r in records]
    for ax in axes:
        ax.set_xscale('log',base=2)
        ax.set_xticks(x,labels=x)
        ax.set_xlim(12,660)
        ax.set_xlabel('Chiplets')
        ax.grid(axis='y',color='#dce2e6',linewidth=.8)
        ax.tick_params(length=3)
    speed = [r['speedup_vs_16'] for r in records]
    mbu = [r['MBU_pct'] for r in records]
    for ax,values,color,suffix in zip(axes,[speed,mbu],['#195785','#00766a'],['×','%']):
        ax.plot(x,values,'o-',color=color,linewidth=2.3,markersize=6)
        for chip,value in zip(x,values):
            ax.annotate(f'{value:.2f}{suffix}',(chip,value),xytext=(0,9),textcoords='offset points',ha='center',fontsize=9,color=color,bbox=dict(facecolor='white',edgecolor='none',pad=0.4))
    axes[0].set(ylabel='End-to-end speedup vs. 16 chiplets',ylim=(0,15.5),yticks=[0,3,6,9,12,15])
    axes[1].set(ylabel='End-to-end read bandwidth utilization (%)',ylim=(0,115),yticks=range(0,101,20))
    fig.text(.065,.045,'Speedup uses layer cycles including setup. Utilization uses BF16-equivalent read bytes and a shared limit of one tile per chiplet per cycle.',fontsize=9,color='#404b54')
    for ext in ('svg','pdf','png'):
        fig.savefig(D/f'scaling.{ext}',dpi=160)
    plt.close(fig)
    with ZipFile(D/'phase-plots.zip','w',ZIP_DEFLATED) as archive:
        for row,path in zip(records,timeline_paths,strict=True):
            n=row['chiplets']
            cycles=row['execution_cycles']
            with np.load(path) as data:
                read=data['phase_bytes']
                owners=data['chiplet_bytes']
            assert read.shape==(13,cycles) and owners.shape==(n,cycles)
            assert read.sum()==owners.sum()==row['read_bytes']
            assert np.isclose(100*read.sum()/(512*n*row['end_to_end_cycles']),row['MBU_pct'])
            starts=np.arange(0,cycles,256)
            active=np.flatnonzero(read.sum(axis=1))
            widths=np.diff(np.r_[starts,cycles])
            rates=np.add.reduceat(read[active],starts,axis=1)/(widths*n*512)*100
            names=['Input norm','Q/K/V','RoPE','Attention inputs','Attention scan','Attention merge','Attention norm','Output projection','Post-attention norm','MLP gate/up','SwiGLU','MLP down','Final residual']
            fig,(top,bottom)=plt.subplots(2,1,figsize=(12,7),layout='constrained')
            top.stackplot(np.r_[starts,cycles],np.c_[rates,rates[:,-1]],step='post',labels=[names[i] for i in active])
            top.axhline(100,color='black',ls='-.',lw=1,label='One read tile / chiplet / cycle')
            top.axhline(100*read.sum()/(n*512*cycles),color='black',ls='--',lw=1,label='Execution mean')
            top.set(xlim=(0,cycles),ylim=(0,105),xlabel='Execution cycle',ylabel='Read bandwidth utilization (%)')
            top.legend(loc='upper center',bbox_to_anchor=(.5,-.16),ncol=4,fontsize=8)
            bottom.bar(np.arange(n),100*owners.sum(axis=1)/(512*cycles))
            bottom.set(xlabel='Chiplet',ylabel='Mean execution MBU (%)',ylim=(0,105))
            fig.suptitle(f'Llama 3-8B · {n} chiplets · phase of admitted reads')
            phase=D/f'{n}-chiplets.svg'
            fig.savefig(phase)
            archive.write(phase,phase.name)
            plt.close(fig)

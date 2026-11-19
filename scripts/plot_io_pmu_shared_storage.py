#!/usr/bin/env python3
"""Measured same-SRAM IO timeline; do not infer occupancy between samples."""
import json
from pathlib import Path
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
ROOT=Path(__file__).resolve().parents[1]
R=json.loads((ROOT/'elasticy/build/io-pmu-shared/results.json').read_text())
D=ROOT/'elasticy/build/io-pmu-shared/plots';D.mkdir(parents=True,exist_ok=True)
C=R['cases']['ideal'];E=C['events'];colors=['#2667a0','#db702e','#32936f']
plt.rcParams.update({'font.family':'DejaVu Sans','font.size':10,'svg.fonttype':'none'})
fig,axes=plt.subplots(3,1,figsize=(12,8.5),gridspec_kw={'height_ratios':[1.5,1.5,1]},layout='constrained')
fig.suptitle('Double-Buffering im selben 512-KiB-PMU-SRAM',fontsize=19,fontweight='bold',x=.06,ha='left')

def segments(ts):
    ranges=[];start=prev=ts[0]
    for t in ts[1:]:
        if t!=prev+1:ranges.append((start,prev-start+1));start=t
        prev=t
    ranges.append((start,prev-start+1))
    return ranges

def timeline(ax,zoom):
    for k in range(3):
        for kind,offset in [('store',.46),('out',0)]:
            ts=[e['cycle'] for e in E[kind] if e['config']==k and not e.get('end',False)]
            ax.broken_barh(segments(ts),(2-k+offset,.32),facecolors=colors[k],alpha=1 if kind=='store' else .48)
    ax.set_yticks([2.16,2.62,1.16,1.62,.16,.62],['A Ausgabe','A SRAM schreiben','B Ausgabe','B SRAM schreiben','C Ausgabe','C SRAM schreiben'])
    ax.set_xlim(*zoom);ax.set_ylim(-.13,3);ax.grid(axis='x',alpha=.15);ax.set_axisbelow(True)
    ax.spines[['top','right','left']].set_visible(False)
    ax.set_xlabel('Simulationstakt ($time / 10)')
timeline(axes[0],(0,14200))
axes[0].set_title('Gesamter Test: A = 512 KiB, B = 1 MiB Datenstrom, C = 512 KiB',loc='left',pad=12)
axes[0].axvspan(1100,10000,color='#edf0f4',zorder=0)
axes[0].text(5550,1.5,'Ausgabe absichtlich blockiert\nVolles SRAM hält B an',ha='center',va='center',color='#4b5563')
timeline(axes[1],(9950,14130))
axes[1].set_title('Vergrößerung: B ersetzt freigegebene A-Tiles; danach folgt C',loc='left',pad=10)
axes[1].annotate('B-Ausgabe: 2.048 Tiles ohne Lücke, II = 1',xy=(12100,1.15),xytext=(11100,2.9),
                 arrowprops={'arrowstyle':'->','color':colors[1]},color=colors[1],fontsize=10)
for k in range(3):
    rows=[e for e in E['store'] if e['config']==k and not e['end']]
    axes[2].scatter([e['cycle'] for e in rows],[e['occupied']*.5 for e in rows],s=3,color=colors[k],label='ABC'[k],rasterized=False)
axes[2].axhline(512,color='#333',ls='--',lw=1)
axes[2].set(xlim=(0,14200),ylim=(-12,550),ylabel='Belegung (KiB)',xlabel='Simulationstakt ($time / 10)')
axes[2].set_title('Gemessene Belegung vor Schreibzugriffen · keine Interpolation zwischen Messpunkten',loc='left',fontsize=10)
axes[2].spines[['top','right']].set_visible(False);axes[2].grid(alpha=.15);axes[2].legend(ncol=3,loc='lower left',title='Eingabekontext',frameon=False)
fig.text(.06,-.025,'Unveränderte SRAM-Instanz: 1.024 × 4.105 Bit inkl. Tags. Kein großer Prefetch-FIFO.\n'
         f"B schreibt erstmals {C['a_input_end_to_b_first_store']} Takte nach As Eingabe-Ende. Idealer Speicherantworter; vorab geladene Konfigurationen.",fontsize=10,color='#4b5563')
for ext in ('png','svg','pdf'):fig.savefig(D/f'io-pmu-shared-storage.{ext}',dpi=170,bbox_inches='tight')
print(D/'io-pmu-shared-storage.png')

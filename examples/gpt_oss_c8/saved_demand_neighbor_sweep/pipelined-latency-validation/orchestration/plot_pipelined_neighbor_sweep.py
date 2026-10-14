#!/usr/bin/env python3
"""Plot the separately controlled bandwidth and pipelined latency experiments."""
import argparse,json
from pathlib import Path
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
from matplotlib.ticker import PercentFormatter

def main():
 p=argparse.ArgumentParser(description=__doc__)
 p.add_argument('summary',type=Path);p.add_argument('--output',type=Path,required=True)
 a=p.parse_args();s=json.loads(a.summary.read_text());rows=s['points']
 plt.rcParams.update({'font.size':10,'axes.spines.top':False,'axes.spines.right':False})
 fig,axes=plt.subplots(2,2,figsize=(12,8))
 for grid,color in [(2,'#2563eb'),(4,'#d97706'),(8,'#0f766e')]:
  rr=sorted((r for r in rows if r['series']=='bandwidth' and r['grid']==grid),key=lambda r:r['credits']/r['period'])
  x=[r['credits']/r['period'] for r in rr]
  for ax,key in [(axes[0,0],'execution_cycles'),(axes[1,0],'memory_roofline_utilization')]:
   y=[r.get(key) if r['status']=='passed' and r.get(key) is not None else float('nan') for r in rr]
   ax.plot(x,y,'o-',color=color,label=f'{grid}×{grid}')
 for ax in axes[:,0]:
  ax.set_xscale('log');ax.set_xticks([.128,.25,.5,1],['0.128','0.25','0.5','1']);ax.minorticks_off()
  ax.set_xlabel('Inter-chiplet tiles/cycle per directed side');ax.legend();ax.grid(alpha=.2)
 axes[0,0].set_title('Bandwidth sweep · original latency-1 boundary')
 rr=sorted((r for r in rows if r['series']=='pipelined_latency'),key=lambda r:r['fifo_latency'])
 for ax,key in [(axes[0,1],'execution_cycles'),(axes[1,1],'memory_roofline_utilization')]:
  for i,r in enumerate(rr):
   v=r.get(key) if r['status']=='passed' else None
   if v is not None:ax.bar(i,v,color='#0f766e',width=.6)
   else:ax.text(i,.05,'TBD',ha='center',transform=ax.get_xaxis_transform(),color='#64748b')
  ax.set_xticks(range(len(rr)),[str(r['fifo_latency']) for r in rr]);ax.set_xlim(-.6,len(rr)-.4)
  ax.set_xlabel('Pipelined per-hop latency (cycles)');ax.grid(axis='y',alpha=.2)
 axes[0,1].set_title('8×8 · BW1 · identical capacity provisioned for L16')
 for ax in axes[0,:]:ax.set_ylabel('Full-layer execution cycles');ax.set_ylim(bottom=0);ax.ticklabel_format(axis='y',style='plain')
 for ax in axes[1,:]:ax.set_ylabel('Full-run external-read utilization');ax.set_ylim(0,1);ax.yaxis.set_major_formatter(PercentFormatter(1))
 fig.suptitle(f'GPT-OSS full-attention layer · BS1 · context {s["context"]:,} · {s["passed"]}/{s["required"]} measurements',fontsize=15)
 fig.text(.02,.025,'Regular-PMU BSV control/address/timing; synthetic payloads. Local memory: 1 tile/cycle/chiplet.\nUtilization includes execution gaps, metadata and padding; excludes configuration. Missing points are not zero. Cross-host baseline: '+s['cross_host_baseline']['status'],fontsize=9)
 fig.tight_layout(rect=(0,.09,1,.95));a.output.mkdir(parents=True,exist_ok=True)
 for ext in ['png','svg']:fig.savefig(a.output/f'sweep.{ext}',dpi=180)
if __name__=='__main__':main()

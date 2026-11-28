"""Plot audited original-phase reads and conservative chiplet gap categories."""
import argparse,json,os,tempfile
from pathlib import Path
os.environ.setdefault('MPLCONFIGDIR',str(Path(tempfile.gettempdir())/'llama-async-matplotlib'))
os.environ.setdefault('XDG_CACHE_HOME',str(Path(tempfile.gettempdir())/'llama-async-font-cache'))
import numpy as np
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
from matplotlib.patches import Patch
COLORS={'input_norm':'#8a8175','qkv':'#377eb8','rope':'#aa88cc','attention_inputs':'#66c2a5','attention_scan':'#009e73','attention_merge':'#88cc99','attention_normalize':'#b6ddba','output_projection':'#e69516','residual_norm':'#9e775a','mlp_gate_up':'#a65aa4','swiglu':'#cf9acb','mlp_down':'#b83b36','final_residual':'#777777'}
GAPS={'no_read_credit':('Kein nutzbarer Read-Credit','#a6a9b0',''), 'no_remaining_config':('Keine weiteren Reads','#ffffff','..'), 'pmu_full':('Alle ausstehenden IO-PMUs bewiesen voll','#f0b9b9','///'), 'unexplained':('Ungeklärt: Vier-Zustände-Nachweis verletzt','#252525','xx')}

def plot(contract,endpoint,gaps,output,title=None):
 assert endpoint['start_cycle']==gaps['start_cycle'] and endpoint['final_output_end_cycle']==gaps['final_end_cycle']
 phase={(r['chiplet'],r['first_execution_cycle']):r for r in endpoint['phase_bins']};windows={(r['chiplet'],r['first_execution_cycle']):r for r in gaps['chiplet_windows']};assert phase.keys()==windows.keys()
 chips=sorted({c for c,_ in phase});nrows=(len(chips)+1)//2;fig,axes=plt.subplots(nrows,2,figsize=(18,2*nrows+3),squeeze=False,sharex=True,sharey=True)
 for idx,chip in enumerate(chips):
  ax=axes[idx%nrows,idx//nrows];rows=[phase[k] for k in sorted(phase) if k[0]==chip];x=np.array([r['first_execution_cycle'] for r in rows]);w=np.array([r['cycles'] for r in rows]);base=np.zeros(len(rows))
  for r in rows:
   g=windows[chip,r['first_execution_cycle']];assert r['cycles']==g['cycles'];assert sum(r['reads_by_phase'].values())==g['states']['loading'],('phase/read-state mismatch',chip,r['first_execution_cycle']);assert sum(g['states'].values())==g['cycles']
  for p in contract['phases']:
   v=100*np.array([r['reads_by_phase'].get(str(p['id']),0) for r in rows])/w
   visible=v!=0
   ax.bar(x[visible],v[visible],width=w[visible],bottom=base[visible],align='edge',color=COLORS.get(p['name'],'#888888'),linewidth=0,rasterized=True);base+=v
  for key,(label,color,hatch) in GAPS.items():
   v=100*np.array([windows[chip,r['first_execution_cycle']]['states'][key] for r in rows])/w
   visible=v!=0
   ax.bar(x[visible],v[visible],width=w[visible],bottom=base[visible],align='edge',color=color,edgecolor='#666666' if hatch else color,hatch=hatch,linewidth=0,rasterized=True);base+=v
  assert np.allclose(base,100);ax.set_ylim(0,100);ax.set_yticks([0,50,100]);ax.set_ylabel(f'Chiplet {chip}\nAnteil (%)');ax.set_xlim(0,endpoint['start_to_final_output_end_cycles']);ax.grid(axis='y',alpha=.15);ax.spines[['top','right']].set_visible(False)
 for i in range(len(chips),nrows*2):axes[i%nrows,i//nrows].set_visible(False)
 for ax in axes[-1]:ax.set_xlabel('Zyklen ab Startsignal nach Instruktionsprogrammierung')
 handles=[Patch(facecolor=COLORS.get(p['name'],'#888888'),label=f"{p['id']}: {p['name']}") for p in contract['phases']]+[Patch(facecolor=c,edgecolor='#666666',hatch=h,label=l) for l,c,h in GAPS.values()]
 fig.legend(handles=handles,loc='lower center',ncol=4,fontsize=9,bbox_to_anchor=(.5,.018))
 fig.suptitle(title or f"{len(chips)} Chiplets · Reads nach Originalphase und belegte Ursachen der Read-Lücken\nStart → finales Output-End: {endpoint['start_to_final_output_end_cycles']:,} Takte · Read-MBU {endpoint['aggregate_read_mbu_percent']:.2f}%",fontsize=17)
 fig.text(.5,.005,'Read-Admission bei 1 Tile/Chiplet/Takt; keine physische DRAM-Busbelegung. Ungeklärte Takte bleiben sichtbar.',ha='center',fontsize=10)
 fig.tight_layout(rect=(0,.15,1,.94));output.parent.mkdir(parents=True,exist_ok=True)
 for ext in ['png','pdf']:fig.savefig(output.with_suffix('.'+ext),dpi=170)
 plt.close(fig)

def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--contract',type=Path,required=True);p.add_argument('--endpoint-audit',type=Path,required=True);p.add_argument('--gap-audit',type=Path,required=True);p.add_argument('--output',type=Path,required=True);a=p.parse_args();plot(*[json.loads(x.read_text()) for x in [a.contract,a.endpoint_audit,a.gap_audit]],a.output)
if __name__=='__main__':main()

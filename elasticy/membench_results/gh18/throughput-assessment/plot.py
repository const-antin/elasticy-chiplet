"""Rebuild the full-fabric issue-opening/current comparison from saved evidence."""
from pathlib import Path
import hashlib, json, os, time
DEST=Path(__file__).resolve().parent; ROOT=DEST.parents[2]; GH=ROOT/'membench_results/gh18'
# After migration, the default regeneration uses only the fresh DAM sweep for
# current timings. The original implementation below remains an archive path.
if (DEST/'latest-dam.json').exists():
 import subprocess, sys
 latest=json.loads((DEST/'latest-dam.json').read_text())
 raise SystemExit(subprocess.call([sys.executable,str(DEST/'plot_dam.py'),
  '--results',str(DEST/latest['results']),'--shuffle',str(DEST/latest['shuffle'])]))
os.environ['MPLCONFIGDIR']=str(ROOT/'build/gh18-graphs/mpl-cache')
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
from matplotlib.backends.backend_pdf import PdfPages
from matplotlib.lines import Line2D
inputs={}
def read(p):
 raw=p.read_bytes();inputs[str(p.relative_to(ROOT))]=hashlib.sha256(raw).hexdigest();return json.loads(raw)
def load(directory, modern=True):
 out={}
 for p in sorted(directory.rglob('results.json')):
  r=read(p)
  if modern:assert r['system']=='full'
  for pt in r['points']:
   if modern:assert pt['payload_correctness']['status']=='passed'
   for phase in ('save','read'):
    t=pt[phase];assert abs(t['throughput']-t['count']/(t['last_cycle']-t['first_cycle']))<1e-10
   out[(r.get('mode','baseline'),r['storage_limit'],pt['tiles'])]=pt
 return out
configs=[('baseline',2,'Baseline · limit 2'),('baseline',20,'Baseline · limit 20'),
 ('accum_chunk',2,'Chunk accumulation · limit 2'),('accum_chunk',20,'Chunk accumulation · limit 20'),
 ('accum_group',2,'Group accumulation · limit 2'),('accum_group',20,'Group accumulation · limit 20'),
 ('repeat',2,'Repeat · limit 2'),('repeat',20,'Repeat · limit 20'),
 ('retile_l2b',20,'Retile linear → blocked'),('retile_b2l',20,'Retile blocked → linear')]
checkpoint=load(GH/'bounded-validation/shared-input-fix/full-sweep')
accum=load(GH/'incremental-drain-cooldown/full')
current=load(GH/'store-cooldown-first-tile/full')
short=load(GH/'short-profile/cleanup/attempt2/full')
short_sweep=load(GH/'short-profile/cleanup/attempt2/short-sweep/full')
short.update(short_sweep)
original={}
for limit in (2,20):original.update(load(ROOT/f'membench_results/storage_limit_{limit}',False))
reproduced=load(GH/'issue-open/full')
before={**original,**reproduced}
expected={(m,l,2**i) for m,l,_ in configs for i in (range(1,9) if m.startswith('retile') else range(11))}
def select(data,m,l):return [data[k] for k in sorted(data,key=lambda k:k[2]) if k[:2]==(m,l) and k in expected]
def state(path):return read(path).get('state','unknown') if path.exists() else 'not started'
issue_state=state(GH/'issue-open/progress.json');current_state=state(GH/'short-profile/cleanup/attempt2/short-sweep/full-progress.json') if short_sweep else state(GH/'short-profile/cleanup/attempt2/full-progress.json') if short else state(GH/'store-cooldown-first-tile/full-progress.json')
progress=read(GH/'issue-open/progress.json') if (GH/'issue-open/progress.json').exists() else {}
outcomes={}
for result in progress.get('cases',[]):
 if result['system']=='full':
  mode,n,limit=result['case'];outcomes[(result['variant'],mode,limit,n)]=result['passed']
old_failed={k[1:] for k,passed in outcomes.items() if k[0]=='gh18-issue-open' and not passed}
new_failed={k[1:] for k,passed in outcomes.items() if k[0]=='gh18-credit-admission' and not passed}
new_count=len(current.keys() & expected);before_count=len(before.keys() & expected)
status=f'Original hardware timings: {before_count}/104 (22 archived; {len(reproduced)} freshly payload-checked). Current store-overlap fix: {new_count}/104 full cases passed.'
if short:status+=f'\nReclamation + handoff candidate: {len(short)} distinct full-fabric cases passed; other points retain their labeled earlier revisions.'
if old_failed or new_failed:status+=f'\nOriginal hardware test failures: {len(old_failed)}. Earlier revision incomplete tests: {len(new_failed)}.'
# One current curve per port: use the newest passing measurement at each N.
latest={**checkpoint,**accum,**current,**short}
series=[(before,'Issue opening',None,':','o'),(latest,'Current verified',None,'-','s')]
with PdfPages(DEST/'throughput.tmp.pdf') as pdf:
 fig,axes=plt.subplots(5,2,figsize=(14,17),sharey=True)
 for ax,(m,l,title) in zip(axes.flat,configs):
  phases=[('save','#1769aa')]+([] if m.startswith('accum_') else [('read','#df7c18')])
  for dataset,label,override,style,marker in series:
   pts=select(dataset,m,l)
   for phase,color in phases:
    ax.plot([p['tiles'] for p in pts],[p[phase]['throughput'] for p in pts],
      color=override or color,linestyle=style,marker=marker,markersize=5,
      markerfacecolor=('none' if label=='Issue opening' else override or color),
      linewidth=1.6,alpha=1)
  notes=[]
  if not select(before,m,l):notes.append('No valid original hardware measurements' if issue_state=='completed' else 'Original hardware measurements pending')
  failed=[k[2] for k in old_failed if k[:2]==(m,l)]
  if failed:notes.append('Original failures: N='+','.join(map(str,sorted(failed))))
  current_incomplete=[k[2] for k in new_failed if k[:2]==(m,l)]
  if current_incomplete:notes.append('Earlier revision timed out: N='+','.join(map(str,sorted(current_incomplete))))
  if notes:ax.text(.03,.04,'\n'.join(notes),transform=ax.transAxes,fontsize=7.5,color='#a02020',va='bottom',bbox=dict(facecolor='white',edgecolor='none',alpha=.85,pad=2))
  ax.axhline(.9,color='gray',linestyle='--',linewidth=.8)
  ax.set_xscale('log',base=2);ax.set(xlim=(.8,1300),ylim=(0,1.06),title=title,xlabel='Tiles per chunk (N)')
  ax.set_xticks([1,4,16,64,256,1024],labels=['1','4','16','64','256','1024']);ax.grid(alpha=.2)
 for ax in axes[:,0]:ax.set_ylabel('Data flits / (last − first cycle)')
 legend=[Line2D([],[],color='#777777',linestyle=':',marker='o',markerfacecolor='none',label='Issue opening: dotted'),
  Line2D([],[],color='#777777',linestyle='-',marker='s',label='Current: newest passing measurement at each N'),
  Line2D([],[],color='#1769aa',label='Store'),Line2D([],[],color='#df7c18',label='Read')]
 fig.legend(handles=legend,loc='upper center',bbox_to_anchor=(.5,.965),ncol=2,fontsize=9)
 fig.suptitle('PMU throughput — issue-opening hardware vs current hardware',fontsize=18,y=.99)
 fig.text(.5,.017,status+'\n'+f'Historical reconstruction: {issue_state}. Current verification: {current_state}.\n'
  'One current curve per port; source revision listed per point in the tables. Full-fabric timings only.\n'
  'Archived original timings lack payload checks. New measurements require payload correctness. Accumulation: store only.\n'
  'Horizontal dashed line: 0.9. Windows include inter-chunk gaps. Retile N ≥ 512 excluded.',ha='center',fontsize=9)
 fig.tight_layout(rect=[0,.115,1,.915]);pdf.savefig(fig);fig.savefig(DEST/'throughput.png',dpi=130);plt.close(fig)
 rows=[]
 for m,l,title in configs:
  for k in sorted((k for k in expected if k[:2]==(m,l)),key=lambda k:k[2]):
   newest=short.get(k) or current.get(k) or accum.get(k) or checkpoint.get(k)
   rev='Reclaim + handoff' if k in short else 'Store overlap' if k in current else 'Accum fix' if k in accum else 'Checkpoint'
   old=before.get(k)
   for phase in (['save'] if m.startswith('accum_') else ['save','read']):
    a=old[phase]['throughput'] if old else None;b=newest[phase]['throughput'] if newest else None
    rows.append([m,l,k[2],'Store' if phase=='save' else 'Read',f'{a:.4f}' if a is not None else 'FAILED' if k in old_failed else 'Pending',f'{b:.4f}' if b is not None else 'Pending',f'{(b/a-1)*100:+.1f}%' if a and b is not None else '—',rev+(' / new failed' if k in new_failed else '')])
 for start in range(0,len(rows),30):
  fig,ax=plt.subplots(figsize=(14,11));ax.axis('off')
  table=ax.table(cellText=rows[start:start+30],colLabels=['Mode','Limit','N','Port','Issue opening','Current verified','Change','Current revision'],cellLoc='center',colWidths=[.18,.06,.07,.07,.15,.15,.09,.16],bbox=[0,.07,1,.86]);table.auto_set_font_size(False);table.set_fontsize(9)
  for (row,col),cell in table.get_celld().items():
   cell.set_edgecolor('#d0d7de')
   if row==0:cell.set_facecolor('#e6edf5');cell.set_text_props(weight='bold')
   elif row%2==0:cell.set_facecolor('#f5f7fa')
  fig.suptitle(f'Full-fabric comparison — measurements {start+1}–{min(start+30,len(rows))} of {len(rows)}',fontsize=16)
  fig.text(.5,.03,'Current revision is recorded per row; unmeasured new-revision points retain explicitly labeled checkpoint results.\nOriginal archived baseline timings are not payload-validated; missing original modes remain pending.',ha='center',fontsize=9)
  pdf.savefig(fig);plt.close(fig)
(DEST/'throughput.tmp.pdf').replace(DEST/'throughput.pdf')
(DEST/'graph-inputs.json').write_text(json.dumps({'scope':'issue-opening vs current, full fabric only','updated_unix':time.time(),'issue_opening_cases':before_count,'issue_opening_reproduced':len(reproduced),'latest_candidate_cases':len(short) if short else new_count,'short_sweep_cases':len(short_sweep),'store_overlap_cases':new_count,'matrix_cases':104,'input_sha256':inputs},indent=2)+'\n')
print(status)

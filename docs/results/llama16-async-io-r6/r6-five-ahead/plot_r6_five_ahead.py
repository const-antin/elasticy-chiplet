"""Measured native R6 IO events; this is not a Llama layer timeline."""
import argparse, collections, hashlib, json, re
from pathlib import Path
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
from matplotlib.lines import Line2D
from matplotlib.patches import Patch

def segments(cycles):
    result=[]
    for t in sorted(cycles):
        if result and result[-1][0]+result[-1][1]==t:
            result[-1]=(result[-1][0],result[-1][1]+1)
        else:result.append((t,1))
    return result

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('run',type=Path)
    parser.add_argument('--output',type=Path,required=True)
    args=parser.parse_args();args.output.mkdir(parents=True,exist_ok=True)
    state=json.loads((args.run/'state.json').read_text());assert state['stage']=='qualified'
    text=(args.run/'same-phase.log').read_text()
    assert hashlib.sha256(text.encode()).hexdigest()==state['cases']['same-phase']['log_sha256']
    requests=collections.defaultdict(list);stores=collections.defaultdict(list)
    for t,ordinal in re.findall(r'ASYNC_INPUT_CLOSE_READ cycle=(\d+) ordinal=(\d+)',text):
        requests[int(ordinal)//64+1].append(int(t))
    for t,k in re.findall(r'DB_STORE cycle=(\d+) config=(\d+) port=\d+ end=0 occupied=\d+',text):
        stores[int(k)].append(int(t))
    output={int(k):int(t) for t,k in re.findall(r'DB_STATE cycle=(\d+) config=(\d+) event=output_config',text)}
    retired={int(k):int(t) for t,k in re.findall(r'DB_STATE cycle=(\d+) config=(\d+) event=output_retired',text)}
    applied={int(k):int(t) for t,k in re.findall(r'INPUT_CLOSE_CONFIG cycle=(\d+) ordinal=(\d+)',text)}
    output[0]=applied[0]
    assert set(output)==set(retired)==set(range(6))
    assert all(len(requests[k])==len(stores[k])==64 for k in range(1,6))
    assert max(t for rows in stores.values() for t in rows)<applied[0]
    colors=['#697586','#3578b8','#159b77','#e49320','#a456a2','#c24b40']
    plt.rcParams.update({'font.size':11,'axes.spines.top':False,'axes.spines.right':False})
    fig,(zoom,full)=plt.subplots(2,1,figsize=(13,8),gridspec_kw={'height_ratios':[1,1.25]},layout='constrained')
    fig.suptitle('R6: Fünf Konfigurationen laden vor der alten Ausgabeseite\nNativer Bluespec-IO/PMU-Test · gleicher Phasenrang · bestehender SRAM',fontsize=15)
    for k in range(1,6):
        y=5-k
        zoom.broken_barh(segments(requests[k]),(y+.07,.22),facecolors=colors[k])
        zoom.broken_barh(segments(stores[k]),(y-.29,.22),facecolors=colors[k],hatch='////',edgecolors='white',linewidth=.2)
    zoom.set(yticks=range(5),yticklabels=list('FEDCB'),xlim=(0,550),ylim=(-.55,4.6),xlabel='Testzyklus',ylabel='Konfiguration')
    zoom.set_title('320 Read-Anfragen ohne Lücke (Zyklen 13–332); alle 320 Tiles bis Zyklus 497 gespeichert',loc='left',fontsize=12)
    zoom.legend(handles=[Patch(facecolor='#697586',label='Read-Anfragen'),Patch(facecolor='#697586',hatch='////',edgecolor='white',label='Stores in die gemeinsame PMU')],loc='upper right',ncol=2)
    for k in range(6):
        y=5-k
        if k:
            full.broken_barh(segments(stores[k]),(y+.08,.22),facecolors=colors[k],hatch='////',edgecolors='white',linewidth=.2)
        full.broken_barh([(output[k],retired[k]-output[k])],(y-.30,.24),facecolors=colors[k],alpha=.8)
        full.text(output[k]+(retired[k]-output[k])/2,y-.18,chr(65+k),ha='center',va='center',color='white',fontsize=9)
    full.axvline(applied[0],color='#555',ls='--',lw=1)
    full.text(applied[0]-28,5.38,'A: Ausführung konfiguriert\nZyklus '+str(applied[0]),ha='right',va='center',fontsize=9)
    full.set(yticks=range(6),yticklabels=list('FEDCBA'),xlim=(0,3800),ylim=(-.55,5.8),xlabel='Testzyklus',ylabel='Konfiguration')
    full.set_title('Prefetch abgeschlossen, bevor A startet; Ausgabe-Kontexte bleiben geordnet',loc='left',fontsize=12)
    for ax in [zoom,full]:ax.grid(axis='x',alpha=.18);ax.set_axisbelow(True)
    full.legend(handles=[Patch(facecolor='#697586',hatch='////',edgecolor='white',label='PMU-Stores'),Patch(facecolor='#697586',alpha=.8,label='Ausgabe-Kontext bis Freigabe (keine Aktivitätsmessung)')],loc='lower right',bbox_to_anchor=(1,-.33),ncol=2,fontsize=10)
    for suffix in ['png','pdf']:fig.savefig(args.output/('five-ahead-timeline.'+suffix),dpi=160)
    plt.close(fig)
    sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
    proof=dict(scope=__doc__,case='same-phase',source_log_sha256=sha(args.run/'same-phase.log'),
               source_state_sha256=sha(args.run/'state.json'),script_sha256=sha(Path(__file__)),
               request_cycles=dict(requests),pmu_store_cycles=dict(stores),output_context_begin=output,
               output_context_retired=retired,old_A_execution_applied=applied[0],
               caveats=['Output bars measure context ownership, not payload activity.',
                        'Test readiness intentionally delays old A; no full-layer performance inference.',
                        'Same SRAM: 1024 frames; this five-ahead case stores 320 future tiles.'])
    (args.output/'five-ahead-timeline-provenance.json').write_text(json.dumps(proof,indent=2)+'\n')

if __name__=='__main__':main()

#!/usr/bin/env python3
"""Prove two-PMU ping-pong buffering and independent reconfiguration in Bluesim."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
from run_chiplet_overlap_hardware import checked

ROOT=Path(__file__).resolve().parents[1]
TOP='mkPMUDoubleBufferTest'
CASES={
    'deep':['+deep'], 'overlap':[], 'serial':['+serial'], 'slow':['+slow'], 'stall':['+stall'],
    'paired_two':['+two-streams'],
    'rolling_single':['+rolling'],
    'rolling_two':['+rolling','+two-streams'],
    'rolling_four':['+rolling','+four-streams'],
    'balanced_four':['+rolling','+four-streams','+fast-memory'],
    'fast_memory_two':['+rolling','+two-streams','+fast-memory'],
    'sustainable_four':['+rolling','+four-streams','+fast-memory','+paced'],
}


def parse(log):
    text=log.read_text()
    assert not re.search(r'FAIL|FATAL|ERROR|timeout',text),str(log)
    passes=re.findall(r'DOUBLE_PASS (.*)',text)
    assert len(passes)==1,f'Missing completion: {log}'
    report={k:int(v) for k,v in re.findall(r'(\w+)=(\d+)',passes[0])}
    results=[dict(kernel=int(k),value=int(v),cycle=int(c),deadline=int(d)) for k,v,c,d in
             re.findall(r'DOUBLE_RESULT kernel=(\d+) value=(\d+) cycle=(\d+) deadline=(\d+)',text)]
    jobs=report['kernels']; streams=report['streams']; rolling=report['rolling']
    configs_expected=1 if rolling else jobs//2
    period=report['request_period']
    assert [r['kernel'] for r in results]==list(range(jobs))
    for r in results:
        k=r['kernel']
        assert r['value']==sum((k*64+i+1)*(k+i+1) for i in range(64))
    partials=[(int(k),int(p),int(v)) for k,p,v in re.findall(r'DOUBLE_PARTIAL kernel=(\d+) partition=(\d+) value=(\d+)',text)]
    assert sorted((k,p) for k,p,v in partials)==[(k,p) for k in range(jobs) for p in range(2)]
    for k,p,v in partials:
        assert v==sum((k*64+i+1)*(k+i+1) for i in range(p,64,2))
    assert report['misses']==sum(r['cycle']>r['deadline'] for r in results)
    events=[dict(lane=l,kernel=int(k),start=int(s),end=int(e)) for l,k,s,e in
            re.findall(r'DOUBLE_EVENT lane=(\w+) kernel=(\d+) start=(\d+) end=(\d+)',text)]
    assert len(events)==jobs*4
    def event(l,k):
        matches=[e for e in events if e['lane']==l and e['kernel']==k]
        assert len(matches)==1 and matches[0]['end']>matches[0]['start']
        return matches[0]
    for k in range(jobs):
        a,c,p,q=[event(l,k) for l in ('HBM_to_A','A_to_B','TP0','TP1')]
        assert c['start']>=a['end']
        assert min(p['start'],q['start'])>=c['end']
        assert min(p['start'],q['start'])>=4096+(k//streams)*period+(k%streams)*(period//streams)+2000+((k//streams)%3)*64+254
        assert results[k]['deadline']==4096+(k//streams+1)*period+(k%streams)*(period//streams)
        results[k].update(request_stream=k%streams,kernel_in_stream=k//streams)
    activation_rows=[tuple(map(int,values)) for values in re.findall(
        r'DOUBLE_ACTIVATION kernel=(\d+) ready=(\d+) replay=(\d+)',text)]
    assert [k for k,_,_ in activation_rows]==list(range(jobs))
    readiness=[]
    for k,ready,replay in activation_rows:
        expected=4096+(k//streams)*period+(k%streams)*(period//streams)+2000+((k//streams)%3)*64+254
        assert ready==expected and replay>=ready
        assert replay>=6350+report['jitter_margin']
        assert min(event('TP0',k)['start'],event('TP1',k)['start'])>=replay
        results[k].update(activation_ready=ready,replay_accepted=replay)
        readiness.append((ready,1))
    readiness.extend((r['cycle'],-1) for r in results)
    ready_jobs=peak_ready_jobs=0
    for _,change in sorted(readiness):
        ready_jobs+=change
        assert ready_jobs>=0
        peak_ready_jobs=max(peak_ready_jobs,ready_jobs)
    assert ready_jobs==0
    configs=[(u,int(e),int(c),int(n or 0)) for u,e,c,n in re.findall(r'DOUBLE_CONFIG unit=(\w+) epoch=(\d+) cycle=(\d+)(?: a_live=(\d+))?',text)]
    assert [e for u,e,_,_ in configs if u=='A']==[0]
    assert [e for u,e,_,_ in configs if u=='B']==list(range(configs_expected))
    retained=[dict(kernel=int(k),born=int(b),reconfig=int(r),used=int(u)) for k,b,r,u in
              re.findall(r'DOUBLE_RETAIN kernel=(\d+) born=(\d+) reconfig=(\d+) used=(\d+)',text)]
    assert len(retained)==report['retained']
    assert all(r['born']<r['reconfig']<r['used'] for r in retained)
    drains=[dict(epoch=int(e),cycle=int(c),a_live=int(n)) for e,c,n in re.findall(r'DOUBLE_DRAIN epoch=(\d+) cycle=(\d+) a_live=(\d+)',text)]
    assert [d['epoch'] for d in drains]==list(range(configs_expected))
    for u,e,c,n in configs:
        if u=='B' and e:
            assert c>=drains[e-1]['cycle']+128
            assert drains[e-1]['cycle']>results[e*2-1]['cycle']
    memory_idle_cycles=sum(event('HBM_to_A',k)['start']-(event('HBM_to_A',k-1)['end']+report['memory_gap']-1) for k in range(1,jobs))
    assert memory_idle_cycles>=0
    busy={lane:set() for lane in ('HBM_to_A','A_to_B','TP0','TP1')}
    for e in events:
        busy[e['lane']].update(range(e['start']+1,e['end']))
    assert len(busy['HBM_to_A'] & busy['A_to_B'] & (busy['TP0'] | busy['TP1']))==report['triple_cycles']
    physical=[tuple(map(int, values)) for values in re.findall(
        r'STORAGE_PHYSICAL\[(\d+),(\d+)\] onchip=(\d+) offchip=(\d+)',text)]
    assert {(x,y) for x,y,_,_ in physical}=={(0,0),(0,1)}
    assert all(offchip==0 for _,_,_,offchip in physical),'Unexpected off-chip spill'
    peak_pages={unit:max(on for x,y,on,_ in physical if y==idx)
                for idx,unit in enumerate(('A','B'))}
    # Steady window excludes startup and drain. Utilization means used issue
    # slots at the configured rate, not just overlapping phase rectangles.
    first,last=(4,jobs-4) if jobs>=20 else (1,jobs-3)
    steady_period=(event('TP0',last)['start']-event('TP0',first)['start'])/(last-first)
    mac_gap=report['mac_gap']
    for k in range(jobs):
        for lane in ('TP0','TP1'):
            e=event(lane,k)
            assert e['end']-e['start']==31*mac_gap+1
    copy_idle=sum(max(0,event('A_to_B',k)['start']-event('A_to_B',k-1)['end']) for k in range(1,jobs))
    boundary_bubbles={lane:[event(lane,k)['start']-(event(lane,k-1)['end']-1)-mac_gap
                           for k in range(first+1,last+1)] for lane in ('TP0','TP1')}
    assert all(x>=0 for values in boundary_bubbles.values() for x in values)
    rolling_reuses=[k for k in range(2,jobs,2) if event('A_to_B',k)['start']<results[k-1]['cycle']]
    if rolling:
        assert report['B_configs']==1 and len(rolling_reuses)>0
        assert report['retained']==0
    else:
        assert report['B_configs']==configs_expected and not rolling_reuses
    intervals=[b['cycle']-a['cycle'] for a,b in zip(results,results[1:])]
    return dict(**report,peak_ready_jobs=peak_ready_jobs,steady_output_period=steady_period,mac_issue_utilization=32*mac_gap/steady_period,memory_issue_utilization=64*report["memory_gap"]/steady_period,copy_issue_utilization=2048/steady_period,copy_idle_cycles=copy_idle,mac_boundary_bubbles=boundary_bubbles,rolling_reuses=rolling_reuses,memory_idle_cycles=memory_idle_cycles,peak_onchip_pages=peak_pages,offchip_pages=0,results=results,events=events,retained_refs=retained,configs=configs,drains=drains,
                mean_output_interval=sum(intervals)/len(intervals))

def plot(reports, destination):
    if 'rolling_two' in reports:
        from pmu_rolling_plot import plot_rolling
        return plot_rolling(reports,destination)
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt
    from matplotlib.ticker import FuncFormatter
    names=[name for name in (('deep','overlap') if 'deep' in reports else ('overlap','serial')) if name in reports]
    if not names: return
    colors=plt.get_cmap('tab10').colors
    fig, axes=plt.subplots(len(names),1,figsize=(15,3.3*len(names)+1.0),squeeze=False,sharex=True)
    limit=max(reports[n]['cycles'] for n in names)
    lanes={'HBM_to_A':3,'A_to_B':2,'TP0':1,'TP1':0}
    for ax,name in zip(axes[:,0],names):
        r=reports[name]
        for e in r['events']:
            y=lanes[e['lane']]
            ax.broken_barh([(e['start'],e['end']-e['start'])],(y-.32,.64),facecolors=[colors[e['kernel']]],alpha=.85)
            ax.text((e['start']+e['end'])/2,y,f"K{e['kernel']}",ha='center',va='center',fontsize=9,color='black')
        for unit,epoch,cycle,live in r['configs']:
            if unit=='B' and epoch:
                ax.axvline(cycle,color='#697581',linestyle=':',linewidth=1)
                ax.text(cycle,3.60,f'B config {epoch+1}',rotation=0,ha='center',va='bottom',fontsize=8,color='#465361')
        ax.set_yticks([0,1,2,3],['TP1 compute','TP0 compute','PMU A → PMU B','Memory → PMU A'])
        ax.set_ylim(-.7,4.0); ax.set_xlim(0,limit*1.015)
        label={'deep':'Continuous prefetch · A: four slots, B: two','overlap':'Two-slot staging control · A: two slots, B: two','serial':'Serialized control'}[name]
        ax.set_title(f"{label} · {r['cycles']:,} cycles · {r['misses']} deadline misses",loc='left',fontsize=12,pad=14)
        ax.spines[['top','right','left']].set_visible(False)
        ax.tick_params(axis='y',length=0)
        ax.grid(axis='x',alpha=.15); ax.set_axisbelow(True)
        ax.xaxis.set_major_formatter(FuncFormatter(lambda x,_:f'{x/1000:g}k'))
    axes[-1,0].set_xlabel('Bluesim cycles')
    fig.suptitle('Two regular PMUs · 10 kernels · two tensor-parallel consumers',x=.13,ha='left',fontsize=16,y=.98)
    fig.text(.13,.025,'A configures once; dotted lines mark B reconfiguration after draining. Memory, transfer, activation and MAC pacing are testbench models.',fontsize=9,color='#465361')
    fig.subplots_adjust(left=.13,right=.99,bottom=.12,top=.87,hspace=.48)
    fig.savefig(destination,dpi=160); plt.close(fig)


def main(default_cases=None, default_output=None):
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--bsc',default=shutil.which('bsc'))
    p.add_argument('--output-dir',type=Path,default=default_output or ROOT/'examples/chiplet_overlap/out/double_buffer_regular')
    p.add_argument('--skip-build',action='store_true')
    p.add_argument('--no-plots',action='store_true')
    p.add_argument('--cases',nargs='+',choices=list(CASES),default=default_cases or ['deep','overlap','serial','slow','stall'])
    args=p.parse_args()
    if not args.bsc: p.error('BSC is required')
    out=args.output_dir.resolve(); build=out/'build-regular'; build.mkdir(parents=True,exist_ok=True)
    env=dict(os.environ,LC_ALL='C',PATH=str(Path(args.bsc).resolve().parent)+os.pathsep+os.environ['PATH'])
    binary=build/'double-buffer'
    if not args.skip_build:
        dirs=[p for name in ['src','test','bsc-contrib/Libraries','res'] for base in [ROOT/'elasticy'/name]
              for p in [base,*sorted(x for x in base.rglob('*') if x.is_dir())]]
        defines=['-D','CHIPLET_SYSTEM','-D','CHIPLET_GRID_N=1',
                 '-D','CACHE_CHIP_NUM_PMU=9','-D','CACHE_CHIP_ENDPOINTS=9',
                 '-D','STORAGE_CAPACITY_TRACE']
        common=[args.bsc,'-sim','-bdir',build,'-simdir',build,'-info-dir',build]
        print('Compiling two production PMUs for Bluesim...',flush=True)
        checked(common+['-u','-cpp','-aggressive-conditions','+RTS','-K256M','-RTS','-steps-max-intervals','100',
            '-p','+:'+':'.join(map(str,dirs)),*defines,'-g',TOP,ROOT/'elasticy/test/PMUDoubleBufferTest.bsv'],out/'build.log',build,env)
        assert '(G0021)' not in (out/'build.log').read_text(),'Never-firing rule'
        # The encoder must execute correctly in Bluesim as well as in RTL.
        checked(common+['-u','-cpp','-aggressive-conditions','-p','+:'+':'.join(map(str,dirs)),
            *defines,'-g','mkPMUTokenDescriptorTest',ROOT/'elasticy/test/PMUTokenDescriptorTest.bsv'],out/'descriptor-build.log',build,env)
        descriptor=build/'descriptor'
        checked(common+['-e','mkPMUTokenDescriptorTest','-Xc++','-O0','-o',descriptor],out/'descriptor-link.log',build,env)
        checked([descriptor],out/'descriptor.log',build,env)
        dt=(out/'descriptor.log').read_text()
        assert 'DESCRIPTOR_PASS buckets=128 descriptor_bits=96 channel_bits=1058' in dt and not re.search(r'FAIL|FATAL|ERROR',dt)
        print('PASS compact descriptor round trips in Bluesim',flush=True)
        print('Linking Bluesim executable...',flush=True)
        checked(common+['-e',TOP,'-parallel-sim-link','4','-Xc++','-O0','-o',binary],out/'link.log',build,env)
    reports={}
    for case in args.cases:
        print('Running '+case+'...',flush=True)
        checked([binary,*CASES[case]],out/f'{case}.log',build,env)
        r=parse(out/f'{case}.log'); reports[case]=r
        if case in ('deep','overlap'):
            assert 45000<=r['cycles']<=60000 and r['misses']==0 and r['retained']>=4
        if case=='deep':
            assert r['A_slots']==4 and r['memory_idle_cycles']==0
            assert all(e['end']-e['start']==63*48+1 for e in r['events'] if e['lane']=='HBM_to_A')
        if case in ('balanced_four','sustainable_four'):
            assert r['mac_issue_utilization']==1.0
            assert all(x==0 for values in r['mac_boundary_bubbles'].values() for x in values)
        if case in ('fast_memory_two','sustainable_four'): assert r['misses']==0
        if case=='sustainable_four':
            assert r['steady_output_period']==2048 and r['peak_ready_jobs']<=2
        if case=='slow': assert r['misses']>0
        if case=='serial': assert r['triple_cycles']==0
        if case=='stall': assert 'DOUBLE_FULL cycle=16000 A=2 B=2 sent=256 copied=128' in (out/f'{case}.log').read_text()
        print(f"PASS {case}: {r['cycles']} cycles, steady period {r['steady_output_period']:.1f}, MAC issue utilization {r['mac_issue_utilization']:.3f}, memory idle {r['memory_idle_cycles']}, triple overlap {r['triple_cycles']}, retained refs {r['retained']}, misses {r['misses']}",flush=True)
    twenty=[r for r in reports.values() if r['kernels']==20]
    if twenty:
        assert all([x['value'] for x in r['results']]==[x['value'] for x in twenty[0]['results']] for r in twenty)
    if 'paired_two' in reports and 'rolling_two' in reports:
        assert reports['rolling_two']['cycles']<reports['paired_two']['cycles']
        assert reports['rolling_two']['steady_output_period']<=3073
    if 'overlap' in reports and 'serial' in reports:
        assert reports['overlap']['cycles']<reports['serial']['cycles']
    report=dict(backend='BSV_PMU',upstream_revision='84d3f93da6f6619360609f227027a322f149743e',model='Bluesim, CHIPLET_SYSTEM: two production SynthBSV_PMU/BSV_PMU regular linked-storage PMUs; fixture controls transfer, paired or persistent streams, fixed round-robin requests, activation timing and two MAC consumers',cases=reports)
    (out/'report.json').write_text(json.dumps(report,indent=2)+'\n')
    if not args.no_plots: plot(reports,out/'timeline.png')
    print('PASS: '+str(out/'report.json'),flush=True)

if __name__=='__main__': main()

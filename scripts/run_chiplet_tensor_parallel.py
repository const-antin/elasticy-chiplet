#!/usr/bin/env python3
"""Run actual elasticy RTL: late activations, two tensor partitions, prefetch/compute controls."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shutil
from run_chiplet_overlap_hardware import checked

ROOT = Path(__file__).resolve().parents[1]
TOP = 'mkChipletTensorParallelTest'
MODES = {
    'early_prefetch': ['+early', '+prefetch'],
    'late_demand': [],
    'late_fast': ['+fast'],
    'late_prefetch': ['+prefetch'],
    'late_fast_prefetch': ['+fast', '+prefetch'],
}
LABELS = {
    'early_prefetch': 'On-time · prefetch · 1× compute',
    'late_demand': 'Late · demand fetch · 1× compute',
    'late_fast': 'Late · demand fetch · 2× compute',
    'late_prefetch': 'Late · prefetch · 1× compute',
    'late_fast_prefetch': 'Late · prefetch · 2× compute',
}


def parse(log, name):
    text = log.read_text()
    assert not re.search(r'FATAL|FAIL|ERROR|timeout', text), f'Hardware error: {log}'
    matches = re.findall(r'TP_PASS cycles=(\d+) kernels=(\d+) overlap_cycles=(\d+) dual_compute_cycles=(\d+) max_slots=(\d+)', text)
    assert len(matches) == 1, f'Missing/duplicate completion: {log}'
    cycles, kernels, overlap, dual, slots = map(int, matches[0])
    assert kernels == 10 and dual > 0
    events = [dict(lane=l, kernel=int(k), start=int(a), end=int(b)) for l,k,a,b in re.findall(
        r'TP_EVENT lane=(\w+) kernel=(\d+) start=(\d+) end=(\d+)', text)]
    results = [(int(k),int(v)) for k,v in re.findall(r'TP_RESULT kernel=(\d+) value=(\d+)', text)]
    partials = [(int(k),int(p),int(v)) for k,p,v in re.findall(r'TP_PARTIAL kernel=(\d+) partition=(\d+) value=(\d+)', text)]
    deliveries = [dict(kernel=int(k),cycle=int(c),deadline=int(d)) for k,c,d in re.findall(
        r'TP_DELIVER kernel=(\d+) cycle=(\d+) deadline=(\d+)', text)]
    ready_pairs = re.findall(r'TP_READY kernel=(\d+) cycle=(\d+)', text)
    ready = {int(k):int(c) for k,c in ready_pairs}
    assert len(events)==50 and len(partials)==20 and len(ready_pairs)==len(ready)==10
    assert [k for k,v in results] == list(range(10))
    assert [d['kernel'] for d in deliveries] == list(range(10))
    def event(k,lane):
        found=[e for e in events if e['kernel']==k and e['lane']==lane]
        assert len(found)==1
        assert found[0]['start'] < found[0]['end']
        return found[0]
    early = '+early' in MODES[name]
    prefetch = '+prefetch' in MODES[name]
    gap = 64 if '+fast' in MODES[name] else 128
    for k,value in results:
        expected=[]
        for p in range(2):
            v=sum((k*64+p*32+i+1)*(k%7+1+p*32+i) for i in range(32))
            assert [(j,q,x) for j,q,x in partials if j==k and q==p] == [(k,p,v)]
            expected.append(v)
        assert value==sum(expected)
        a,w,c0,c1,t=[event(k,l) for l in ('activation_RX','weight_DMA','compute_0','compute_1','reduction_TX')]
        assert a['start']==4096+k*5000+(0 if early else 2000+(k%3)*64)
        assert a['end']-a['start']==254
        for c in (c0,c1):
            assert c['start']>=max(a['end'],w['end'],ready[k])
            assert c['end']-c['start']==31*gap+1, 'MAC throughput differs from configured provision'
            if k:
                assert c['start']>=event(k-1,'reduction_TX')['end']
        assert max(c0['start'],c1['start']) < min(c0['end'],c1['end'])
        assert t['start']>=max(c0['end'],c1['end']) and t['end']-t['start']==256
        assert deliveries[k]['cycle']==t['end'] and deliveries[k]['deadline']==4096+(k+1)*5000
        if not prefetch:
            assert w['start']>=a['end']
            if k:
                assert w['start']>=event(k-1,'reduction_TX')['start']
    assert slots==(2 if prefetch else 1)
    assert (overlap>0) if prefetch else (overlap==0)
    intervals=[deliveries[k]['cycle']-deliveries[k-1]['cycle'] for k in range(1,10)]
    misses=sum(d['cycle']>d['deadline'] for d in deliveries)
    return dict(cycles=cycles, outputs=[v for k,v in results], events=events, deliveries=deliveries,
                deadline_misses=misses, mean_output_interval=sum(intervals)/len(intervals),
                offered_rate_fraction=5000/(sum(intervals)/len(intervals)),
                overlap_cycles=overlap, dual_compute_cycles=dual, max_slots=slots)


def plot(reports, path):
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt
    from matplotlib.patches import Patch
    names=[name for name in MODES if name in reports]
    fig,axes=plt.subplots(len(names),1,figsize=(17,2.5*len(names)+1.5),sharex=True, squeeze=False)
    axes=axes[:,0]
    colors=plt.get_cmap('tab10').colors
    lanes=['weight_DMA','activation_RX','compute_0','compute_1','reduction_TX']
    labels=['Weight DMA → PMU','Activation receive','TP partition 0','TP partition 1','Reduction / result']
    xmax=max(r['cycles'] for r in reports.values())+1000
    for ax,name in zip(axes,names):
        r=reports[name]
        for e in r['events']:
            row=lanes.index(e['lane'])
            ax.broken_barh([(e['start'],e['end']-e['start'])],(row-.31,.62),facecolors=colors[e['kernel']])
        for d in r['deliveries']:
            ax.axvline(d['deadline'],color='#cbd5e1',lw=.7,ls='--',zorder=0)
            ax.scatter([d['cycle']],[4.55],s=30,marker='x' if d['cycle']>d['deadline'] else 'o',color=colors[d['kernel']])
        ax.set_yticks(range(5),labels)
        ax.set_ylim(4.9,-.8)
        ax.set_xlim(0,xmax)
        ax.grid(axis='x',alpha=.18)
        ax.set_title(f"{LABELS[name]}    |    {r['mean_output_interval']:,.0f} cycles/output    |    {r['deadline_misses']}/10 deadlines missed",loc='left',fontsize=12,weight='bold')
        ax.spines[['top','right']].set_visible(False)
    axes[-1].set_xlabel('RTL simulation cycle · dashed lines: one output due every 5,000 cycles · ×: late output')
    fig.suptitle('Late inputs: prefetching + compute headroom meet the output deadlines',fontsize=19,weight='bold',y=.992)
    fig.text(.5,.955,'Actual elasticy IO → 3 metadata stages → PMU / L2 · two BSV MAC consumers · ten independent vectors',ha='center',fontsize=11)
    fig.legend(handles=[Patch(color=colors[k],label=f'K{k}') for k in range(10)],loc='lower center',ncol=10,frameon=False)
    fig.tight_layout(rect=(0,.04,1,.947),h_pad=1.9)
    fig.savefig(path,dpi=150)
    plt.close(fig)


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--bsc',default=shutil.which('bsc'))
    p.add_argument('--output-dir',type=Path,default=ROOT/'examples/chiplet_overlap/out/tensor_parallel_regular')
    p.add_argument('--build-dir',type=Path,help='Optional cache directory; use only with matching build defines')
    p.add_argument('--skip-build',action='store_true')
    p.add_argument('--report-only',action='store_true')
    p.add_argument('--no-plots',action='store_true')
    p.add_argument('--jobs',type=int,default=2)
    args=p.parse_args()
    out=args.output_dir.resolve(); out.mkdir(parents=True,exist_ok=True)
    build=(args.build_dir or out/'build').resolve(); build.mkdir(parents=True,exist_ok=True)
    env=dict(os.environ,LC_ALL='C')
    binary=build/'chiplet-tensor-parallel'
    if not args.skip_build and not args.report_only:
        if not args.bsc or not shutil.which('iverilog'): p.error('BSC and Icarus are required')
        dirs=[]
        for name in ['src','test','bsc-contrib/Libraries','res']:
            base=ROOT/'elasticy'/name
            dirs += [base,*sorted(x for x in base.rglob('*') if x.is_dir())]
        common=[args.bsc,'-verilog','-bdir',build,'-vdir',build,'-info-dir',build]
        print('Compiling tensor-parallel RTL...',flush=True)
        checked(common+['-u','-cpp','-aggressive-conditions','+RTS','-K256M','-RTS','-steps-max-intervals','100',
            '-p','+:'+':'.join(map(str,dirs)),'-D','CHIPLET_SYSTEM','-D','CHIPLET_GRID_N=1',
            '-D','CACHE_CHIP_NUM_PMU=9','-D','CACHE_CHIP_ENDPOINTS=9','-D','ADDRESS_STREAM_EXTERNAL_MEMORY',
            '-g',TOP,ROOT/'elasticy/test/SCU/Groups/ChipletTensorParallelTest.bsv'],out/'build.log',build,env)
        assert '(G0021)' not in (out/'build.log').read_text(), 'Never-firing hardware rule'
        print('Linking Icarus executable...',flush=True)
        checked(common+['-e',TOP,'-vsim','iverilog','-o',binary],out/'link.log',build,env)
    def run(name):
        log=out/f'{name}.log'
        if not args.report_only:
            print(f'Running {name}...',flush=True)
            checked([binary,*MODES[name]],log,build,env)
        r=parse(log,name)
        print(f"{name}: {r['cycles']:,} cycles; interval {r['mean_output_interval']:,.1f}; missed {r['deadline_misses']}/10",flush=True)
        return name,r
    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        reports=dict(pool.map(run,MODES))
    ideal=reports['early_prefetch']; best=reports['late_fast_prefetch']
    assert all(r['outputs']==best['outputs'] for r in reports.values())
    assert ideal['deadline_misses']==best['deadline_misses']==0
    assert abs(best['mean_output_interval']-5000)<1
    assert abs(ideal['mean_output_interval']-best['mean_output_interval'])<1
    assert all(reports[n]['deadline_misses']>0 for n in ('late_demand','late_fast','late_prefetch'))
    assert 45000<=best['cycles']<=55000
    report=dict(model='Elasticy generated RTL / Icarus; actual IO+3Meta+regular linked-storage PMU; two fixture MACs and modeled activation/reduction links',
                params=dict(kernels=10,partitions=2,words_per_partition=32,period=5000,epoch=4096,late_offset=2000,jitter=[0,64,128],
                            normal_mac_gap=128,fast_mac_gap=64,memory_gap=48,weight_slots=2,activation_inbox_vectors=10),modes=reports)
    (out/'report.json').write_text(json.dumps(report,indent=2)+'\n')
    if not args.no_plots: plot(reports,out/'timeline.png')
    rows=''.join(f"<tr><td>{LABELS[n]}</td><td>{r['cycles']:,}</td><td>{r['mean_output_interval']:,.0f}</td><td>{r['deadline_misses']}/10</td></tr>" for n,r in reports.items())
    (out/'index.html').write_text('''<!doctype html><html lang="en"><meta charset="utf-8"><title>Elasticy: late-input tensor parallelism</title>
<style>body{font:18px/1.5 system-ui;margin:40px;color:#24354b;max-width:1700px}img{width:100%}td,th{padding:10px;text-align:left}</style>
<h1>Meeting output deadlines when activations arrive late</h1>
<p>Ten independent inputs are offered every 5,000 cycles. Both tensor partitions wait for the same activation vector, delayed by 2,000–2,128 cycles. Each computes a disjoint weight shard; the combined result then incurs 256 cycles of reduction/link timing.</p>
<p><strong>Prefetching plus 2× compute throughput meets all ten deadlines and recovers the on-time output rate.</strong> Either mechanism alone misses deadlines. Prefetch alone can retain the output cadence with a later phase; compute headroom also restores the deadline. Output throughput and arithmetic utilization are different metrics.</p>
<table><tr><th>Mode</th><th>Completion cycle</th><th>Mean cycles/output</th><th>Missed deadlines</th></tr>'''+rows+'''</table>
<p>All 20 partial sums and 10 reductions in every run match an independent reference. The real IO → 3 metadata stages → PMU path issues, buffers and replays 640 checked weight reads. Both End streams and hardware completion are required. Two bounded weight slots and ten bounded activation inbox slots are modeled; the offered input schedule does not slow down when the consumers stall.</p>
<p>The two arithmetic consumers are BSV fixture MACs, not mapped PCUs; their issue interval changes from 128 to 64 cycles to model 2× effective compute capacity. Activation broadcast and reduction latency are fixture models, not physical NoC or collective implementations. Kernels here are independent input vectors with tensor-parallel shards, not the dependent chain in the earlier demo. Regular BSV_PMU and Icarus are used. Physical-link limits are unchanged.</p>
<a href="report.json">Verified results and traces</a>'''+('' if args.no_plots else '<p><img src="timeline.png" alt="Five hardware timelines comparing prefetch and compute provision"></p>')+'</html>')
    print(f'PASS: numerical results, tensor partition overlap, fixed arrivals, deadlines, bounded weights, controls and RTL completion.\n{out/"index.html"}',flush=True)

if __name__=='__main__': main()

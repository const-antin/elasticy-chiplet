"""Plot measured persistent-PMU Bluesim traces and explicit bandwidth controls."""
def plot_rolling(reports, destination):
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt
    from matplotlib.ticker import FuncFormatter
    names=[n for n in ('paired_two','rolling_two','sustainable_four') if n in reports]
    colors=['#287ead','#d98032','#50a16c','#9868b3']
    labels={
        'paired_two':'Pair-wise B reconfiguration · 2 request streams · original memory rate',
        'rolling_two':'Persistent A + B · 2 request streams · original memory rate',
        'sustainable_four':'Persistent A + B · 4 rate-matched streams · 50% more memory bandwidth',
    }
    lanes={'HBM_to_A':3,'A_to_B':2,'TP0':1,'TP1':0}
    fig,axes=plt.subplots(len(names),1,figsize=(16,3.35*len(names)+1.3),sharex=True,squeeze=False)
    limit=max(reports[n]['cycles'] for n in names)
    for ax,name in zip(axes[:,0],names):
        r=reports[name]; streams=r['streams']
        for e in r['events']:
            k=e['kernel']; stream=k%streams; y=lanes[e['lane']]
            ax.broken_barh([(e['start'],e['end']-e['start'])],(y-.29,.58),facecolors=colors[stream],alpha=.88)
            ax.text((e['start']+e['end'])/2,y,f'R{stream}K{k//streams}',ha='center',va='center',fontsize=7,color='white')
        for unit,epoch,cycle,_ in r['configs']:
            if unit=='B' and epoch: ax.axvline(cycle,color='#66717b',linestyle=':',lw=.9,alpha=.6)
        for k in range(r['kernels']):
            period=r['request_period']
            ready=4096+(k//streams)*period+(k%streams)*(period//streams)+2000+((k//streams)%3)*64+254
            ax.plot(ready,1.48,marker='v',ms=4,color=colors[k%streams],linestyle='none')
        ax.set_title(labels[name],loc='left',fontsize=12,pad=27)
        ax.text(0,1.035,f"{r['steady_output_period']:,.0f} cycles/output · {r['mac_issue_utilization']:.1%} MAC issue-slot utilization · {r['misses']} deadline misses · {r['B_configs']} B config(s)",transform=ax.transAxes,fontsize=10,color='#465361')
        ax.text(1,1.035,f"{r['cycles']:,} cycles total",transform=ax.transAxes,ha='right',fontsize=10,color='#465361')
        ax.set_yticks([0,1,2,3],['TP1 compute','TP0 compute','PMU A → PMU B','Memory → PMU A'])
        ax.set_ylim(-.55,3.65); ax.set_xlim(0,limit*1.015)
        ax.spines[['top','right','left']].set_visible(False)
        ax.tick_params(axis='y',length=0); ax.grid(axis='x',alpha=.15); ax.set_axisbelow(True)
        ax.xaxis.set_major_formatter(FuncFormatter(lambda x,_:f'{x/1000:g}k'))
    axes[-1,0].set_xlabel('Bluesim cycles')
    fig.suptitle('Rolling PMU buffers and independent requests · 20 checked jobs per panel',x=.12,ha='left',fontsize=16,y=.983)
    fig.text(.12,.034,'Colors: request streams. Triangles: activations ready. Dots: B configs. Bottom: 8,192 cycles/stream; 128-cycle startup jitter margin. A: 4 slots, B: 2.',fontsize=9,color='#465361')
    fig.text(.12,.012,'Regular BSV_PMU hardware; paced memory/copy links, activation readiness and two MAC consumers are testbench models. Bars include issue pacing.',fontsize=9,color='#465361')
    fig.subplots_adjust(left=.12,right=.99,bottom=.10,top=.90,hspace=.54)
    fig.savefig(destination,dpi=160); plt.close(fig)

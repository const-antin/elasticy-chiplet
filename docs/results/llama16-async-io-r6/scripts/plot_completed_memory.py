"""Plot completed, audited Llama runs; never turn unknown gaps into full PMUs.

The phase panel uses primary read-admission cycles. The separate reload panel
uses PMU physical-access cycles; it must not be stacked into primary gaps.
"""
from pathlib import Path
import argparse, hashlib, json
from plot_phase_gaps import plot, COLORS, plt, np

def validate(endpoint, gaps, addresses, combined, summary):
    assert summary['stage'] in ('audited', 'unexplained_gaps_require_diagnosis')
    assert combined['passed']
    assert summary['log_sha256']==endpoint['log_sha256']==addresses['log_sha256']==combined['log_sha256']
    duration=endpoint['final_output_end_cycle']-endpoint['start_cycle']
    assert duration==endpoint['start_to_final_output_end_cycles']==combined['duration_cycles']>0
    assert gaps['start_cycle']==combined['start_cycle']==endpoint['start_cycle']
    assert gaps['final_end_cycle']==combined['final_output_end_cycle']==endpoint['final_output_end_cycle']
    assert summary['four_state_proof_pass']==gaps['four_state_proof_pass']
    def indexed(rows):
        out={(r['chiplet'],r['first_execution_cycle']):r for r in rows}
        assert len(out)==len(rows), 'duplicate plot bin'
        return out
    phase=indexed(endpoint['phase_bins']);states=indexed(gaps['chiplet_windows']);traffic=indexed(combined['bins'])
    assert phase.keys()==states.keys()==traffic.keys()
    chips=sorted({c for c,_ in phase});assert chips==list(range(16))
    for chip in chips:
        cursor=0
        for key in sorted(k for k in phase if k[0]==chip):
            a,b,c=phase[key],states[key],traffic[key]
            assert a['first_execution_cycle']==cursor and a['cycles']>0
            assert a['cycles']==b['cycles']==c['cycles']
            primary=sum(a['reads_by_phase'].values())
            assert primary==b['states']['loading']==c['primary']
            assert sum(b['states'].values())==a['cycles']
            assert all(v>=0 for v in a['reads_by_phase'].values())
            assert all(v>=0 for v in b['states'].values())
            assert c['pmu_load']>=0 and c['pmu_accum']>=0
            cursor+=a['cycles']
        assert cursor==duration, 'missing execution tail'
    total=sum(sum(r['reads_by_phase'].values()) for r in phase.values())
    reloads=sum(r['pmu_load']+r['pmu_accum'] for r in traffic.values())
    assert total==endpoint['read_tiles']==combined['primary_reads']==summary['read_tiles']
    assert reloads==combined['pmu_physical_reads_in_interval']
    expected=100*total/(len(chips)*duration)
    assert abs(expected-endpoint['aggregate_read_mbu_percent'])<1e-9
    assert abs(expected-combined['useful_read_mbu_percent'])<1e-9
    unknown=sum(u['cycles']['unexplained'] for u in gaps['units'])
    assert sum(r['states']['unexplained'] for r in states.values())<=unknown, 'chiplet gaps lack IO-unit evidence'
    assert bool(gaps['four_state_proof_pass'])==(unknown==0)
    return phase,traffic,unknown

def render(contract, endpoint, gaps, combined, out, label):
    duration=endpoint['start_to_final_output_end_cycles']
    subtitle=f"Start → finales Output-End: {duration:,} Takte · Nutzdaten-Read-MBU {endpoint['aggregate_read_mbu_percent']:.2f}%"
    plot(contract,endpoint,gaps,out/'phase-and-gaps',title=label+'\n'+subtitle)
    rows=endpoint['phase_bins'];times=sorted({r['first_execution_cycle'] for r in rows})
    widths=np.array([next(r['cycles'] for r in rows if r['first_execution_cycle']==t) for t in times])
    x=np.array(times);base=np.zeros(len(times));chips=len({r['chiplet'] for r in rows})
    fig,(primary,reload)=plt.subplots(2,1,figsize=(13,8),sharex=True)
    for phase in contract['phases']:
        values=np.array([sum(r['reads_by_phase'].get(str(phase['id']),0) for r in rows if r['first_execution_cycle']==t) for t in times])*100/(chips*widths)
        if np.any(values):primary.bar(x,values,bottom=base,width=widths,align='edge',color=COLORS.get(phase['name'],'#888888'),label=f"{phase['id']}: {phase['name']}",linewidth=0)
        base+=values
    primary.axhline(100,color='black',ls='--',lw=1,label='1 Tile / Chiplet / Takt')
    primary.set_ylim(0,105);primary.set_ylabel('Nutzdaten-Read-MBU (%)')
    primary.legend(ncol=4,fontsize=8,loc='lower center',bbox_to_anchor=(.5,1.02),frameon=False)
    base=np.zeros(len(times))
    for key,label2,color in [('pmu_load','PMU-Reloads','#8c564b'),('pmu_accum','PMU-Akkumulations-Reads','#c49c94')]:
        values=np.array([sum(r[key] for r in combined['bins'] if r['first_execution_cycle']==t) for t in times])*100/(chips*widths)
        reload.bar(x,values,bottom=base,width=widths,align='edge',color=color,label=label2,linewidth=0);base+=values
    reload.set_ylabel('Zusätzliche PMU-Reads\n(% von 1 Tile / Chiplet / Takt)')
    reload.set_ylim(0,max(1,float(base.max())*1.12));reload.legend(frameon=False)
    reload.set_xlabel('Zyklen ab Startsignal nach Instruktionsprogrammierung')
    for ax in (primary,reload):ax.set_xlim(0,duration);ax.grid(axis='y',alpha=.15);ax.set_axisbelow(True)
    fig.suptitle(label+'\n'+subtitle,fontsize=14)
    fig.text(.5,.015,'Oben: IO-Read-Admission. Unten: späterer physischer PMU-Zugriff. Keine gemeinsame Cycle-Stacksumme oder DRAM-Busbelegung.',ha='center',fontsize=9)
    fig.tight_layout(rect=(0,.045,1,.90))
    for ext in ('png','pdf'):fig.savefig(out/('aggregate-and-reloads.'+ext),dpi=160)
    plt.close(fig)

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('audit',type=Path);p.add_argument('--contract',type=Path,required=True)
    p.add_argument('--output',type=Path,required=True);p.add_argument('--label',required=True)
    a=p.parse_args();names=['endpoint.json','gaps.json','addresses-and-spills.json','combined-memory-accounting.json','summary.json']
    data=[json.loads((a.audit/n).read_text()) for n in names]
    _,_,unknown=validate(*data)
    contract=json.loads(a.contract.read_text())
    phases={str(p['id']) for p in contract['phases']}
    assert len(phases)==len(contract['phases'])
    assert all(set(r['reads_by_phase'])<=phases for r in data[0]['phase_bins'])
    expected={(u['node'],u['x'],u['y'],u['chiplet']) for u in contract['io_units']}
    observed=[(u['node'],u['x'],u['y'],u['chiplet']) for u in data[1]['units']]
    assert len(observed)==len(expected) and set(observed)==expected, 'wrong IO-unit coverage'
    a.output.mkdir(parents=True,exist_ok=False)
    render(contract,data[0],data[1],data[3],a.output,a.label)
    sha=lambda f:hashlib.sha256(f.read_bytes()).hexdigest()
    proof=dict(scope=__doc__,label=a.label,inputs={n:sha(a.audit/n) for n in names},contract_sha256=sha(a.contract),
               script_sha256=sha(Path(__file__)),phase_plot_script_sha256=sha(Path(__file__).with_name('plot_phase_gaps.py')),
               four_state_proof_pass=data[1]['four_state_proof_pass'],unexplained_unit_cycles=unknown,
               output_files={f.name:sha(f) for f in a.output.iterdir()},full_goal_proven=False)
    (a.output/'plot-provenance.json').write_text(json.dumps(proof,indent=2)+'\n')
    print(json.dumps(dict(output=str(a.output),four_state_proof_pass=proof['four_state_proof_pass'],unexplained_unit_cycles=unknown)))

if __name__=='__main__':main()

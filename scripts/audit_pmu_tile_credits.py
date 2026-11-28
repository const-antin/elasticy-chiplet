"""Audit physical PMU reads against per-tile grants and terminal counters.

This is a per-PMU accounting proof, not proof of a shared chiplet budget.
Admission-to-BRAM latency is allowed; no read may spend a future credit.
"""
import collections, json, re

EVENT = re.compile(r'^ASYNC_PMU_READ cc=(\d+) x=(\d+) y=(\d+) grant=([01]) load=([01]) accum=([01])$',re.M)
STATS = re.compile(r'^MEMORY_TRAFFIC (.*)$',re.M)

def audit(text):
    events=collections.defaultdict(list)
    for m in EVENT.finditer(text):
        cc,x,y,g,load,accum=map(int,m.groups())
        assert load+accum<=1,('two reads on PMU port',cc,x,y)
        events[x,y].append((cc,g,load+accum))
    stats={}
    for raw in STATS.findall(text):
        row=json.loads(raw);key=row['x'],row['y']
        assert key not in stats,('duplicate terminal PMU stats',key)
        stats[key]=row
    assert stats,'missing terminal PMU stats'
    assert set(events)<=set(stats),'unaccounted PMU event source'
    results=[]
    for key,row in sorted(stats.items()):
        granted=reads=0;prev=-1
        for cc,g,r in events[key]:
            assert cc>prev,('duplicate or out-of-order cycle',key,cc,prev)
            prev=cc;granted+=g;reads+=r
            assert reads<=granted,('physical reads exceed admitted tile credits',key,cc,reads,granted)
        assert granted==row['offchip_read_grants'],('grant trace/counter mismatch',key,granted,row['offchip_read_grants'])
        assert reads==row['offchip_reads'],('read trace/counter mismatch',key,reads,row['offchip_reads'])
        results.append(dict(x=key[0],y=key[1],grants=granted,physical_reads=reads,unused_grants=granted-reads))
    return dict(passed=True,scope=__doc__,pmus=results,shared_chiplet_budget_proven=False)

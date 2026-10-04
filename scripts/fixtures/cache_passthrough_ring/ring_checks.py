"""Exact seven-case payload/control classifier from the accepted native proof."""
import json
import re

CASES=[('original-hints-on',0), *[(kind,mode) for kind in ('current-hints-on','current-hints-off') for mode in (0,1,2)]]

def require(ok,message):
    if not ok:raise ValueError(message)

def check_inventory(rows):
    values=[(row['kind'],row['mode']) for row in rows]
    require(len(values)==len(set(values))==7 and set(values)==set(CASES),'All seven unique native ring cases required')

def check_log(text,kind,mode,exit_code):
    require((kind,mode) in CASES,'Unknown native ring case')
    text=text.replace('\\n','\n').replace('\\r','\r')
    failure=re.compile(r'(?<![A-Za-z])(?:fail(?:ed|ure)?|fatal|error|mismatch|panic|sigfpe|assert(?:ion)?)(?![A-Za-z])',re.I)
    fatal='open chunk spans 32768 tiles'
    if kind=='original-hints-on' or mode==2:
        allowed=re.compile(r'^(?:(?:fatal|error|fail):\s*)?CachePMU\[2,0\]: open chunk spans 32768 tiles, exceeding the 32768 addressable per stream; tile addresses have wrapped onto live data$',re.I|re.M)
        require(len(allowed.findall(text))==1 and not failure.search(allowed.sub('',text)),
                'Unexpected additional native fatal/failure beyond the exact overrun control')
        require(exit_code in (0,1) and text.count(fatal)==1 and 'exceeding the 32768 addressable per stream' in text and
                'CACHE_PASSTHROUGH_RING_PASS' not in text and not any(x in text for x in ('ERROR','RING_TIMEOUT','SIGFPE')),
                'Actual original/ordinary overrun diagnostic was not reproduced')
        return dict(status='RED_REPRODUCED' if kind=='original-hints-on' else 'ORDINARY_GUARD_PRESERVED')
    require(not failure.search(text),'Unexpected native payload/transport fatal/failure')
    require(exit_code==0 and text.count('CACHE_PASSTHROUGH_RING_PASS full_period=32768 leases=2')==1 and
            not any(x in text for x in ('ERROR','RING_TIMEOUT','RING_EARLY_END',fatal)),
            'Native payload/End/drain case failed')
    matches=re.findall(r'^RING_LEASE_PASS lease=(\d+) written=(\d+) received=(\d+) quiet=(\d+) max_backlog=(\d+) requests=(\d+) responses=(\d+)$',text,re.M)
    leases=[dict(zip(('lease','written','received','quiet','max_backlog','requests','responses'),map(int,row))) for row in matches]
    require(len(leases)==2 and [row['lease'] for row in leases]==[0,1] and
            all(row['written']==row['received']==65793 and row['quiet']==256 and row['requests']==row['responses']
                for row in leases),'Full two-lease payload/quiet/AXI counters did not complete')
    zero_backing = all(row['requests']==0 for row in leases)
    if zero_backing and kind=='current-hints-on' and mode==0:
        traffic_rows=re.findall(r'^CACHE_TRAFFIC (\{[^\n]+\})$',text,re.M)
        offchip_rows=re.findall(r'^CACHE_OFFCHIP (\{[^\n]+\})$',text,re.M)
        require(len(traffic_rows)==len(offchip_rows)==1,'All-hit zero-backing counter ledger missing')
        traffic=json.loads(traffic_rows[0]);offchip=json.loads(offchip_rows[0])
        require(traffic.get('hints')==1 and traffic.get('read_hits')==131586 and
                traffic.get('read_misses')==0 and traffic.get('dirty_writebacks_to_l2')==0 and
                type(traffic.get('dirty_evictions')) is int and traffic['dirty_evictions']>0 and
                traffic.get('dead_writebacks_dropped')==traffic['dirty_evictions'],
                'Zero backing lacks complete L1 all-hit/dead-drop proof')
        expected_offchip={'tiles_read','tiles_written','masked_write_beats','cold_read_bursts',
                          'reread_bursts','read_bursts','write_bursts'}
        require(set(offchip)==expected_offchip and all(type(v) is int and v==0 for v in offchip.values()),
                'Zero-backing off-chip counter inventory differs')
    else:
        require(all(row['requests']>0 for row in leases),'Full two-lease payload/quiet/AXI counters did not complete')
    holds=re.findall(r'^RING_FULL_BACKPRESSURE_PASS written=(\d+) received=(\d+) held_cycles=(\d+)$',text,re.M)
    if mode==0:require(not holds and all(row['max_backlog']<=256 for row in leases),'Small live window bound failed')
    else:require(len(holds)==2 and all(32768<=int(w)<=32769 and int(r)==0 and int(t)==256 for w,r,t in holds),
                 'Full-ring unread-data backpressure/resume witness missing')
    return dict(status='GREEN_PAYLOAD_END_DRAIN_PASS',leases=leases,held_windows=[list(map(int,row)) for row in holds])

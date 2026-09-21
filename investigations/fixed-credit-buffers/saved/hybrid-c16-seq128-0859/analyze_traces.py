#!/usr/bin/env python3
"""Streaming issue52 trace summary. No simulation or input files are modified.
Usage: analyze_traces.py CASE_OR_GRAPH RUN_DIR [-o summary.json] [--intervals]
Only observed-traffic windows are called active; they are not exact config lifetime.
"""
import argparse, collections, gzip, json, pathlib, re
KV = re.compile(r'([A-Za-z_]\w*)[:=]\s*(\d+)')
IC = re.compile(r'\[IC_STATS CC:(\d+)\] (OUTPUT|INPUT|LINK|ROUTER) (\d+) (\d+) (.*)')
FLIT = re.compile(r'\[CC:\s*(\d+)\]\s*(CU -> VC Interconnect|VC Interconnect -> CU) \[Port\s*(\d+)\] \((\d+),\s*(\d+)\) to \((\d+),\s*(\d+)\): Flit: (.*)')
GPID = re.compile(r'StreamID\s*\{\s*id:\s*(\d+),\s*compute_type:\s*(ComputeType_\w+)\s*\}\s*,\s*pid:\s*(\d+)')
PMU = re.compile(r'PMU_SNAP\[(\d+),(\d+)\] cc=(\d+)(.*)')
SEL = re.compile(r'\[SELECT_(TRACE|HB|CFG) t=(\d+)(?: sid=(\d+))?\] (.*)')
def lines(path):
    with (gzip.open(path, 'rt', errors='replace') if path.suffix == '.gz' else path.open(errors='replace')) as f:
        yield from f

def artifacts(root):
    choices = list(root.rglob('PackedConfigs.bsv')) if root.is_dir() else [root]
    if len(choices) != 1:
        raise SystemExit('Pass a config/graph directory containing exactly one PackedConfigs.bsv; found %d' % len(choices))
    bsv = choices[0]; configs = []
    for m in re.finditer(r'Reconfigurable\w+_Config config_(\d+)\s*=.*?\n\s*\};', bsv.read_text(), re.S):
        body = m.group(); sid = re.search(r'^\s*id:\s*StreamID\s*\{\s*id:\s*(\d+),\s*compute_type:\s*(\w+)',body,re.M)
        loc = re.search(r'placement:.*?x:\s*fromInteger\((\d+)\),\s*y:\s*fromInteger\((\d+)\)',body)
        if sid:
            configs.append(dict(gid=int(m[1]),sid=int(sid[1]),ct=sid[2],location=list(map(int,loc.groups())) if loc else None,is_reader=bool(re.search(r'direction:\s*tagged Read',body)),reader_file_path_ids=list(map(int,re.findall(r'file_path_id:\s*(\d+)',body))),reader_scalar_metadata='scalar_metadata: True' in body,operators=dict(re.findall(r'^\s*(\w+): tagged Valid \(tagged Tag_(\w+)',body,re.M))))
    side = bsv.with_name('bluesim_channel_map.json')
    edges = json.loads(side.read_text())['edges'] if side.exists() else []
    by_gid = {c['gid']:c for c in configs}
    lookup = collections.defaultdict(list)
    for n,e in enumerate(edges):
        e = dict(e); e['edge_index'] = n
        loc = by_gid.get(e.get('dst_gid'),{}).get('location') or [None,None]
        key = (e['dst_ct'],e['dst_sid'],e['dst_pid'],e.get('dst_x',loc[0]),e.get('dst_y',loc[1]))
        lookup[key].append(e)
    return bsv, configs, lookup

def main():
    ap=argparse.ArgumentParser(description=__doc__); ap.add_argument('case',type=pathlib.Path);ap.add_argument('run',type=pathlib.Path);ap.add_argument('-o','--output',type=pathlib.Path);ap.add_argument('--intervals',action='store_true');ap.add_argument('--grid-x',type=int,default=4);ap.add_argument('--grid-n',type=int,default=1);ap.add_argument('--ic-offset',type=int,nargs=2,metavar=('X','Y'),help='Known global offset shared by all logs; enables endpoint-window cropping');ap.add_argument('--ic-clock-offset',type=int,default=0,help='Add to IC CC to match flit CC');a=ap.parse_args()
    bsv,configs,lookup=artifacts(a.case)
    def offset(chip):
        if a.ic_offset is not None:return a.ic_offset
        m=re.search(r'chip_(\d+)$',chip)
        if not m:raise SystemExit('Cannot infer chip index: '+chip)
        index=int(m[1]);return [(index%a.grid_x)*(2*a.grid_n+1),(index//a.grid_x)*(2*a.grid_n+2)]
    logs=sorted(a.run.rglob('chip_*.log*'))
    logs=[p for p in logs if p.is_file() and (p.name.endswith('.log') or p.name.endswith('.log.gz'))]
    if not logs: raise SystemExit('No chip_*.log or chip_*.log.gz found')
    # Prevent double counting a compressed and uncompressed copy.
    if len({str(p).removesuffix('.gz') for p in logs}) != len(logs): raise SystemExit('Duplicate plain/gzip log copies; select a narrower run directory')
    activity={}; select={}; windows={}; warnings=[]
    for path in logs:
        chip=str(path.relative_to(a.run)).removesuffix('.gz').removesuffix('.log')
        for line in lines(path):
            m=FLIT.search(line)
            if m:
                cc=int(m[1]); direction='injected' if m[2].startswith('CU') else 'consumed'; port=int(m[3]);sx,sy,dx,dy=map(int,m.group(4,5,6,7)); msg=m[8]; g=GPID.search(msg)
                if not g: continue
                sid,ct,pid=int(g[1]),g[2],int(g[3]);key=(chip,ct,sid,pid,dx,dy,sx,sy)
                row=activity.setdefault(key,dict(chip=chip,logical_edge_key=[ct,sid,pid,dx,dy,sx,sy],destination=[ct,sid,pid,dx,dy],source_location=[sx,sy],mapping_candidates=lookup.get((ct,sid,pid,dx,dy),[])))
                d=row.setdefault(direction,dict(count=0,first_cc=cc,last_cc=cc,max_gap=0,message_kinds={}))
                if d['count']:
                    gap=cc-d['last_cc']; bucket=str(gap) if gap<=8 else ('9-16' if gap<=16 else '17-64' if gap<=64 else '65-256' if gap<=256 else '>256')
                    hist=d.setdefault('gap_histogram',{});hist[bucket]=hist.get(bucket,0)+1
                d['max_gap']=max(d['max_gap'],cc-d['last_cc']);d['last_cc']=cc;d['count']+=1
                kind=re.search(r'body:\s*(?:tagged\s+)?(Tag_\w+)',msg);kind=kind[1] if kind else 'unknown';d['message_kinds'][kind]=d['message_kinds'].get(kind,0)+1
                if kind=='Tag_Data':
                    data=d.setdefault('data_messages',dict(count=0,first_cc=cc,last_cc=cc,max_gap=0,gap_histogram={},payload_kinds={}))
                    sub=re.search(r'Tag_Data\s*<\s*(?:tagged\s+)?(Tag_\w+)',msg);sub=sub[1] if sub else 'unknown'
                    data['payload_kinds'][sub]=data['payload_kinds'].get(sub,0)+1
                    if data['count']:
                        gap=cc-data['last_cc'];bucket=str(gap) if gap<=8 else ('9-16' if gap<=16 else '17-64' if gap<=64 else '65-256' if gap<=256 else '>256')
                        data['gap_histogram'][bucket]=data['gap_histogram'].get(bucket,0)+1;data['max_gap']=max(data['max_gap'],gap)
                    data['last_cc']=cc;data['count']+=1
                    span=cc-data['first_cc'];data['inter_event_rate']=(data['count']-1)/span if span else None
                # Global-coordinate endpoint windows. Only safe to join local IC when offset known zero.
                endpoint=(chip,dx,dy,pid) if direction=='consumed' else (chip,sx,sy,port)
                w=windows.setdefault((direction,)+endpoint,[cc,cc]);w[1]=cc
            m=SEL.search(line)
            if m:
                typ,t,sid,body=m.groups();sid=sid or (re.search(r'sid=(\d+)',body)[1] if re.search(r'sid=(\d+)',body) else '?')
                key=(chip,sid);r=select.setdefault(key,dict(chip=chip,sid=sid,first_time=int(t),last_time=int(t),events={},step_emissions=0,commits=0,discards=0,last_heartbeat=None,candidate_gids=[c['gid'] for c in configs if str(c['sid'])==sid and 'Select' in c['operators'].values()]))
                r['last_time']=int(t);r['events'][typ]=r['events'].get(typ,0)+1
                r['step_emissions']+=int(bool(re.search(r'(?:step0|step i=\d+) fired:',body)));r['commits']+=int('commit_emission:' in body);r['discards']+=int('commit_discard:' in body)
                if typ=='HB':r['last_heartbeat']=dict((k,int(v)) for k,v in KV.findall(body))
    aggregates={}; intervals=[];pmus={}
    for path in logs:
        chip=str(path.relative_to(a.run)).removesuffix('.gz').removesuffix('.log');prev={};prev_pmu={};pending=None
        def commit_pmu():
            nonlocal pending
            if pending is None:return
            x,y,cc,fields=pending;key=(x,y);r=pmus.setdefault((chip,x,y),dict(chip=chip,location=[x,y],samples=0,modulo16_deltas={},last={}))
            r['samples']+=1;r['last']=fields
            if key in prev_pmu:
                pc,pf=prev_pmu[key];r['observed_cycles_modulo16']=r.get('observed_cycles_modulo16',0)+(cc-pc)%65536
                # Only these fields are cumulative counts; occupancy and pending flags are gauges.
                for k in ('oc_tiles_w','oc_tiles_r','evicted','tiles_loaded','data_out','own_on','own_oc','spilled_to_nbr','hosted_for_nbr','nbr_lines_served'):
                    if k in fields and k in pf:r['modulo16_deltas'][k]=r['modulo16_deltas'].get(k,0)+(fields[k]-pf[k])%65536
            prev_pmu[key]=(cc,fields);pending=None
        for line in lines(path):
            m=PMU.search(line)
            if m:
                commit_pmu();pending=(int(m[1]),int(m[2]),int(m[3]),dict((k,int(v)) for k,v in KV.findall(m[4])));continue
            if pending and line.startswith(('  load_state:','  traffic:','  rd_block:','  alloc:')):
                pending[3].update((k,int(v)) for k,v in KV.findall(line));continue
            m=IC.search(line)
            if not m:continue
            cc,kind,x,y,tail=m.groups();cc,x,y=map(int,(cc,x,y));port=int(tail.split()[0]) if kind in ('OUTPUT','INPUT') else None
            if kind=='ROUTER':
                dem,con=tail.split('CONTENTION',1);vals={'DEMAND_'+k:int(v) for k,v in KV.findall(dem)};vals.update({'CONTENTION_'+k:int(v) for k,v in KV.findall(con)})
            else:vals={k:int(v) for k,v in KV.findall(tail)}
            key=(kind,x,y,port);r=aggregates.setdefault((chip,)+key,dict(chip=chip,kind=kind,local_location=[x,y],port=port,samples=0,total_delta={},observed_interval_cycles=0,traffic_window_delta={},traffic_window_cycles=0,last_cumulative={}))
            r['samples']+=1;r['last_cumulative']=vals
            if key in prev:
                pc,pv=prev[key];dt=cc-pc
                if dt<=0: warnings.append('Non-increasing IC clock: '+chip)
                else:
                    delta={k:(v-pv[k])%2**32 for k,v in vals.items() if k in pv};r['observed_interval_cycles']+=dt
                    for k,v in delta.items():r['total_delta'][k]=r['total_delta'].get(k,0)+v
                    if kind in ('OUTPUT','INPUT'):
                        direction='consumed' if kind=='OUTPUT' else 'injected'
                        w=windows.get((direction,chip,x+offset(chip)[0],y+offset(chip)[1],port))
                        # Whole contained intervals only: do not fabricate partial-window counts.
                        if w and pc+a.ic_clock_offset>=w[0] and cc+a.ic_clock_offset<=w[1]:
                            r['traffic_window_cycles']+=dt
                            for k,v in delta.items():r['traffic_window_delta'][k]=r['traffic_window_delta'].get(k,0)+v
                    # Retain exact windows separately; coordinate equivalence must be explicitly asserted.
                    if a.intervals:intervals.append(dict(chip=chip,kind=kind,local_location=[x,y],port=port,start_cc=pc,end_cc=cc,delta=delta))
            prev[key]=(cc,vals)
        commit_pmu()
    # Active cycle cropping is opt-in: global/local coordinate equality and clock alignment cannot be inferred.
    for r in aggregates.values():
        r['global_location']=[v+o for v,o in zip(r['local_location'],offset(r['chip']))]
    reader_edges=[]
    readers={c['gid']:c for c in configs if c['is_reader']}
    for row in activity.values():
        candidates=[e for e in row['mapping_candidates'] if e.get('src_gid') in readers and readers[e['src_gid']]['location']==row['source_location']]
        if candidates:
            r=dict(row);r['reader_gids']=sorted(set(e['src_gid'] for e in candidates));r['reader_identities']=[readers[g] for g in r['reader_gids']]
            for direction in ('injected','consumed'):
                if direction in r:
                    d=r[direction];span=d['last_cc']-d['first_cc'];d['inter_event_rate']=(d['count']-1)/span if span else None
            reader_edges.append(r)
    out=dict(schema_version=2,geometry=dict(grid_x=a.grid_x,grid_n=a.grid_n,chip_width=2*a.grid_n+1,chip_height=2*a.grid_n+2,ic_clock_offset=a.ic_clock_offset),reader_edges=reader_edges,config=str(bsv),logs=[str(p) for p in logs],operators=configs,edges=list(activity.values()),select=list(select.values()),ic=list(aggregates.values()),pmu=list(pmus.values()),observed_endpoint_windows=[dict(direction=k[0],chip=k[1],global_location=list(k[2:4]),port=k[4],first_cc=v[0],last_cc=v[1]) for k,v in windows.items()],warnings=sorted(set(warnings)),limitations=['IC totals include post-completion idle; use observed endpoint windows and aligned interval data to crop, never rank cumulative STARVED as root cause.','Chip offsets use DAM Geometry and row-major chip index; defaults grid_x=4 grid_n=1. IC clock and flit clock require alignment.','Observed traffic windows exclude startup starvation and trailing deadlock; they are not scheduler activation lifetimes.','CRED_STALL is return-credit FIFO full; CONS_STALL means consumer did not ack; BLOCKED does not require pending traffic.','No causal attribution from stall rankings. Counters overlap across endpoints and hops.','PMU cumulative counters and snapshot clock wrap at 16 bits; deltas assume fewer than65536 events between samples; interleaved PMU multiline dumps may be ambiguous.','Select sid-only logs may merge multiple colocated or replicated configs; candidate gids expose ambiguity.','Flit counts include control and end tokens; data_messages excludes them; payload_kinds splits tiles/references. Internal stage edges absent from sidecar.','Edge rows remain per-log-chip; join logical_edge_key across source/destination chips if both directions needed. Control response IDs may coincidentally match a data edge; use Tag_Data counts for throughput.','Reader labels refer to IO groups with an AddressStream Read; fused metadata operators may transform/replicate their egress. These are group-edge throughput, not direct memory-grant or raw-reader counters.'])
    if a.intervals:out['ic_intervals']=intervals
    text=json.dumps(out,indent=2)+'\n'
    if a.output:a.output.write_text(text)
    else:print(text,end='')
if __name__=='__main__':main()

#!/usr/bin/env python3
"""Stream READER_* / AW_* logs into per-configuration reader saturation metrics.
Usage: analyze_reader_events.py LOG_OR_DIRECTORY [...] [-o report.json]
"""
import argparse
import collections
import gzip
import json
from pathlib import Path
import re

EVENT = re.compile(r'\[(READER_(?:CONFIG|CLEAR|ISSUE|RESPONSE|OUTPUT|CREDIT)|AW_TRACE|AW_END)\s+([^\]]+)\]')
KV = re.compile(r'(\w+):([^\s]+)')


def fields(body):
    return {k: int(v) if re.fullmatch(r'-?\d+', v) else v for k, v in KV.findall(body)}


def wrapper(instance):
    # BSC hierarchy delimiters vary. Only exact suffix stripping is permitted.
    return re.sub(r'(?:\.|/|__)engine$', '', instance)


class Interval:
    def __init__(self, chip, instance, epoch, f, cc, inferred=False):
        self.row = dict(chip=chip, instance=instance, epoch=epoch,
                        file_path_id=f.get('file_path_id'), sid=f.get('sid'),
                        pid=f.get('pid'), config_cycle=cc, inferred_config=inferred,
                        self_start=f.get('self'), bits=f.get('bits'), read=f.get('read', 1))
        self.count = collections.Counter()
        self.first, self.last = {}, {}
        self.gaps = {k: collections.Counter() for k in ('issue', 'response', 'output')}
        self.pending = self.queued = self.reserved = 0
        self.peaks = collections.Counter()
        self.time = collections.Counter()
        self.snapshot = collections.Counter()
        self.clock = cc
        self.errors = []

    def advance(self, cc, credit):
        dt = cc - self.clock
        if dt < 0:
            raise ValueError('Trace cycle reversal')
        if 'issue' in self.first:
            self.time['cycles'] += dt
            for k, v in [('pending', self.pending), ('queued', self.queued), ('reserved', self.reserved)]:
                self.time[k + '_cycle_sum'] += dt*v
            if self.reserved >= 8:
                self.time['reserved_full8_cycles'] += dt
            if self.queued > 0:
                self.time['queued_positive_cycles'] += dt
            self.time['credit_unknown_cycles' if credit is None else ('credit_zero_cycles' if credit == 0 else 'credit_positive_cycles')] += dt
        self.clock = cc

    def events(self, cc, batch):
        delta = collections.Counter()
        for kind, f in batch:
            if kind == 'OUTPUT' and f.get('end', 0):
                self.count['end'] += 1
                self.row['end_cycle'] = cc
                continue
            k = kind.lower()
            self.count[k] += 1
            delta[k] += 1
            if k in self.last:
                self.gaps[k][cc-self.last[k]] += 1
            self.first.setdefault(k, cc)
            self.last[k] = cc
        self.pending += delta['issue']-delta['response']
        self.queued += delta['response']-delta['output']
        self.reserved += delta['issue']-delta['output']
        for k, v in [('pending', self.pending), ('queued', self.queued), ('reserved', self.reserved)]:
            self.peaks[k] = max(self.peaks[k], v)
            if v < 0 and len(self.errors) < 8:
                self.errors.append(f'{k} negative ({v}) at {cc}: incomplete trace or identity mismatch')
        if self.reserved > 8 and len(self.errors) < 8:
            self.errors.append(f'reserved >8 ({self.reserved}) at {cc}')
        if delta['issue'] or delta['output']:
            self.snapshot = self.time.copy()
            self.row['active_last_cycle'] = cc

    def finish(self, boundary=None):
        r = dict(self.row, counts=dict(self.count), boundary_cycle=boundary)
        for k in self.gaps:
            n=self.count[k]; first=self.first.get(k); last=self.last.get(k)
            span = last-first if n else None
            r[k] = dict(count=n, first_cycle=first, last_cycle=last,
                        span_cycles=span, inclusive_window_cycles=span+1 if n else None,
                        events_per_inclusive_cycle=n/(span+1) if n else None,
                        count_over_last_minus_first=n/span if span else None,
                        gap_histogram={str(g):v for g,v in sorted(self.gaps[k].items())})
        duration=self.snapshot['cycles']
        r['observed_active_window'] = dict(first_issue_cycle=self.first.get('issue'),
            last_issue_or_data_output_cycle=self.row.get('active_last_cycle'),
            elapsed_cycles=duration, integrals=dict(self.snapshot),
            fractions={k: self.snapshot[k]/duration if duration else None for k in
                       ('reserved_full8_cycles','queued_positive_cycles','credit_positive_cycles','credit_zero_cycles','credit_unknown_cycles')},
            mean_occupancy={k:self.snapshot[k+'_cycle_sum']/duration if duration else None for k in ('pending','queued','reserved')})
        r['peak_post_cycle_occupancy']=dict(self.peaks)
        r['final_occupancy']=dict(pending=self.pending,queued=self.queued,reserved=self.reserved)
        r['warnings']=self.errors
        return r


def analyze(paths):
    rows=[]; writers={}; warnings=[]
    for path in paths:
        chip=str(path).removesuffix('.gz').removesuffix('.log')
        active={}; epochs=collections.Counter(); credits={}
        def process(cc, events):
            # Integrate prior post-cycle state before applying this cycle's changes.
            # Missing credit history remains unknown, never filled backward.
            for inst,obj in active.items():
                obj.advance(cc, credits.get(wrapper(inst)))
            groups=collections.defaultdict(list)
            for typ,f in events:
                if typ.startswith('AW_'):
                    key=(chip,f.get('file_path_id'))
                    w=writers.setdefault(key,dict(chip=chip,file_path_id=key[1],trace_count=0,end_count=0,first_cycle=cc,last_cycle=cc))
                    w['trace_count' if typ=='AW_TRACE' else 'end_count']+=1;w['last_cycle']=cc
                    continue
                inst=str(f['instance']);kind=typ.removeprefix('READER_')
                if kind=='CREDIT':
                    credits[inst]=f['after']; continue
                if kind in ('CONFIG','CLEAR'):
                    if inst in active:
                        if groups[inst]:
                            active[inst].events(cc,groups.pop(inst))
                        rows.append(active.pop(inst).finish(cc))
                    if kind=='CONFIG':
                        epochs[inst]+=1;active[inst]=Interval(chip,inst,epochs[inst],f,cc)
                else:
                    if inst not in active:
                        epochs[inst]+=1;active[inst]=Interval(chip,inst,epochs[inst],f,cc,True)
                    groups[inst].append((kind,f))
            for inst,batch in groups.items():
                if batch: active[inst].events(cc,batch)
        opener=gzip.open if path.suffix=='.gz' else open
        cc=None;batch=[]
        with opener(path,'rt',errors='replace') as inp:
            for line in inp:
                for m in EVENT.finditer(line):
                    f=fields(m[2]);t=f.get('CC')
                    if not isinstance(t,int):continue
                    if m[1].startswith('READER_') and 'instance' not in f:
                        warnings.append(f'{path}: missing instance; skipped event');continue
                    if cc is not None and t<cc:raise ValueError(f'{path}: event cycle reversal {cc}->{t}')
                    if cc is not None and t!=cc:process(cc,batch);batch=[]
                    cc=t;batch.append((m[1],f))
        if batch:process(cc,batch)
        rows.extend(obj.finish() for obj in active.values())
    return dict(readers=rows,writers=list(writers.values()),warnings=warnings,
        limitations=[
            'Observed active windows run first issue to last issue/data-output; they include no-work/control gaps and are not proof of continuously runnable demand.',
            'OUTPUT accepts into wrapper FIFO, not the network. End tokens are counted separately from data.',
            'Occupancy is post-cycle aggregate issue/response/output balance; same-cycle ordering is intentionally ignored. Full8 does not prove issue stall when a same-cycle release allows issue.',
            'Credit state is matched only by exact engine suffix removal. Missing match remains unknown; zero credit is unavailable, not proof of the sole blocker. Unknown pre-first-credit history is not filled backward.',
            'Elapsed-window fractions integrate post-cycle states over [first issue,last issue or output), excluding terminal cycle. Gaps are inter-event cycle differences, not classified stalls.',
            'No-work, setup, command dependence, adapter gating and implicit scheduling conflicts remain ambiguous without launch/readiness events.',
            'Configuration may cancel queued output; reset occupancy at configuration boundaries. Verify percent-m hierarchy, clock alignment, complete logs and unchanged runtime before causal interpretation.'])


def main():
    ap=argparse.ArgumentParser(description=__doc__);ap.add_argument('inputs',nargs='+',type=Path);ap.add_argument('-o','--output',type=Path);a=ap.parse_args()
    paths=[]
    for p in a.inputs:
        paths.extend(sorted(q for q in p.rglob('*.log*') if q.name.endswith(('.log','.log.gz'))) if p.is_dir() else [p])
    if len({str(p.resolve()).removesuffix('.gz') for p in paths}) != len(paths):
        ap.error('Duplicate plain/gzip or repeated log paths; select one copy')
    report=analyze(paths);text=json.dumps(report,indent=2)+'\n'
    if a.output:a.output.write_text(text)
    else:print(text,end='')

if __name__=='__main__':main()

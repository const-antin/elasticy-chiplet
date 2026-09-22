#!/usr/bin/env python3
"""Estimate MMU issue progress from existing local PMU output traces.

Only supports the verified scalar1 monolithic three-buffer configuration: A
outputs on lane0, W/C on lane1. Two pipeline entries separate A's output from
the MMU; this is a bounded issue proxy, not final end-to-end utilization.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT/'designs'))
from design import Design

p = argparse.ArgumentParser(description=__doc__)
p.add_argument('point', type=Path)
p.add_argument('--size', type=int, default=1024)
p.add_argument('--output', type=Path)
a = p.parse_args()
point = a.point.resolve()
config_file = point/'hwsim/graph/PackedConfigs.bsv'
config = config_file.read_text()
for lane, expected in [(1,0),(2,1),(3,1)]:
    fields = re.findall(rf'^    pmu{lane}: tagged Valid .*$', config, re.M)
    if lane == 1:
        fields = [f for f in fields if 'internal PMU token loop' in f]
    assert len(fields) == 16 and all(f'data_output_idx: {expected},' in f for f in fields), 'trace lane isolation not established'
design = Design.load(ROOT/'designs/monolithic-n4-4x4.json')
runs = list((point/'hwsim/dam').glob('run-*'))
assert len(runs) == 1, 'pass a point with exactly one bound runtime'
run = runs[0]
assert json.loads((run/'config.json').read_text())['scalar_bits'] == 1
instructions = (point/'step/instructions.hex').read_text().splitlines()
start = max(9+int(instructions[0],16), 8*16+1)
expected_per_mmu = (a.size//16)**3//16
counts = []
event_cycles = []
latest = 0
for i, node in enumerate(design.nodes()):
    units = node.units('MMU')
    assert len(units) == 1
    x,y = units[0].local_x, units[0].local_y
    pattern = re.compile(rf'^\[(\d+)\] RMU\[{x},{y}\] DATA_OUT: enqueued tile to output_fifos\[0\]')
    log = run/f'chip_{i}.log'
    byte_limit = log.stat().st_size
    count = 0
    cycles = []
    first = last = None
    with log.open('rb') as stream:
        while stream.tell() < byte_limit:
            line = stream.readline().decode(errors='replace')
            m = pattern.match(line)
            if m:
                cycle = int(m[1])//10
                count += 1
                if count <= expected_per_mmu:
                    cycles.append(cycle)
                first = cycle if first is None else first
                last = cycle
                latest = max(latest, cycle)
            m = re.match(r'\[CC:\s*(\d+)\]',line)
            if m:
                latest = max(latest,int(m[1]))
    # A stream contains at most one End; subtract it conservatively even before
    # it arrives. Two one-entry FIFOs account for the remaining issue lead.
    upper = min(expected_per_mmu, count)
    lower = max(0, min(expected_per_mmu, count-3))
    event_cycles.append(cycles)
    counts.append(dict(node=i,local_mmu_xy=[x,y],a_output_events=count,
                       issued_lower=lower,issued_upper=upper,
                       first_cycle=first,last_cycle=last,snapshot_log_bytes=byte_limit))
elapsed = latest-start
lower = sum(n['issued_lower'] for n in counts)
upper = sum(n['issued_upper'] for n in counts)
result = dict(run_dir=str(run),start_cycle=start,latest_trace_cycle=latest,
              elapsed_cycles=elapsed,expected_matmul_tiles=expected_per_mmu*16,
              issue_progress_lower=lower/(expected_per_mmu*16),
              issue_progress_upper=upper/(expected_per_mmu*16),
              issue_utilization_lower=lower/(16*elapsed),
              issue_utilization_upper=upper/(16*elapsed),nodes=counts,
              config_sha256=hashlib.sha256(config_file.read_bytes()).hexdigest(),
              caveats=['Snapshots of live logs are not simultaneous; buffering and epoch skew add uncertainty beyond the per-MMU two-entry bound.',
                       'Counts include at most one End per A stream, conservatively subtracted in lower bound.',
                       'This estimates issued tile multiplies; final completion includes output accumulation/reduction/drain.',
                       'BSV time units divided by10 for this legacy monolithic timing model.'])
# Fixed warmup: every MMU must have emitted its first 128 operand tiles.
# Use one common wall-clock interval, retaining stalls within that interval.
if all(len(c) >= 128 for c in event_cycles):
    window_start = max(c[127] for c in event_cycles)
    window_end = min(c[-1] for c in event_cycles)
    if window_end > window_start:
        beats = [sum(window_start < t <= window_end for t in c) for c in event_cycles]
        capacity = 16*(window_end-window_start)
        result['steady_state'] = dict(
            warmup_tiles_per_mmu=128, start_cycle_exclusive=window_start,
            end_cycle_inclusive=window_end, cycles=window_end-window_start,
            a_output_tiles=sum(beats), a_output_rate=sum(beats)/capacity,
            issue_utilization_lower=max(0,sum(beats)-16*3)/capacity,
            issue_utilization_upper=min(1,(sum(beats)+16*3)/capacity),
            method='Common interval after all MMUs emit 128 payloads, ending at earliest last observed payload; includes all intervening stalls. Issue proxy allows three tiles per MMU of endpoint uncertainty.')
text = json.dumps(result,indent=2)+'\n'
if a.output:
    a.output.write_text(text)
print(json.dumps({k:v for k,v in result.items() if k not in ('nodes','caveats')},indent=2))

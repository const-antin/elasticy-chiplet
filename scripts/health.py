#!/usr/bin/env python3
"""Run health: distinguishes draining / livelock / wedge / done.

A livelock advances [CC:] happily while completing nothing, so watching CC is
not enough (this is how FA@#8 burned 40 min).  The signal is the gap between
the current cycle and the last EndToken.
"""
import re, sys, os
ccre = re.compile(rb'\[CC: *(\d+)\]')
done = re.compile(rb'Test complete at cycle (\d+)')
dead = re.compile(rb'DEADLOCK DETECTED at cycle (\d+)')
for path in sys.argv[1:]:
    if not os.path.exists(path):
        print(f"  {os.path.basename(os.path.dirname(path)) or path:<12} (no log)"); continue
    cc = 0; last_end = None; fin = None; dl = None; n_end = 0
    for ln in open(path, 'rb'):
        m = ccre.search(ln)
        if m: cc = int(m.group(1))
        if b'EndToken' in ln or b'inner_stream_end' in ln:
            last_end = cc; n_end += 1
        m = done.search(ln)
        if m: fin = int(m.group(1))
        m = dead.search(ln)
        if m: dl = int(m.group(1))
    tag = os.path.basename(path).replace('run_', '').replace('.log', '')
    if fin:   print(f"  {tag:<12} DONE  Test complete at {fin:,}"); continue
    if dl:    print(f"  {tag:<12} DEAD  deadlock at {dl:,}"); continue
    lag = (cc - last_end) if last_end else cc
    state = "LIVELOCK?" if lag > 15000 else ("draining" if lag < 5000 else "stalling")
    le = f"{last_end:,}" if last_end else "never"
    print(f"  {tag:<12} {state:<10} CC={cc:,}  lastEnd={le}  lag={lag:,}  ends={n_end}")

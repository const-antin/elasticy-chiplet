#!/usr/bin/env python3
"""Summarize native PMU spill timing without treating exit zero as success."""
import collections
import hashlib
import json
from pathlib import Path
import re
import sys


def histogram(values):
    return dict(sorted(collections.Counter(values).items()))


def analyze(path):
    text = path.read_text()
    repeated = "PASS repeat neighbor profile:" in text
    if not ("PASS passthrough neighbor boundary:" in text or repeated) or re.search(
        r"(?m)^.*(?:FAIL|FATAL|Error:)", text
    ):
        raise ValueError(f"Native fixture did not pass: {path}")
    traffic = [tuple(map(int, m)) for m in re.findall(
        r"OFFCHIP_TRANSACTIONS stores=(\d+) reads=(\d+) eviction_writes=(\d+)", text
    )]
    if len(traffic) != (3 if repeated else 2) or any(any(t) for t in traffic):
        raise ValueError(f"Expected every endpoint to report zero off-chip traffic: {traffic}")
    events = {}
    for stage in ("SERVE", "ARRIVE"):
        events[stage] = []
        for cycle, owner, vp, idx, tile in re.findall(
            rf"PROFILE {stage} cycle=(\d+)(?: owner=(\d+))? vp=(\d+) idx=(\d+) tile=(\d+)", text
        ):
            events[stage].append(dict(cycle=int(cycle), owner=int(owner or 0),
                                      vp=int(vp), idx=int(idx), tile=int(tile)))
    outputs = [tuple(map(int, m)) for m in re.findall(
        r"PROFILE OUTPUT cycle=(\d+) tile=(\d+)", text)]
    served = {e["tile"]: e for e in events["SERVE"]}
    arrived = {e["tile"]: e for e in events["ARRIVE"]}
    if len(events["SERVE"]) != len(events["ARRIVE"]) or any(
        a["tile"] != b["tile"] for a,b in zip(events["SERVE"], events["ARRIVE"])
    ):
        raise ValueError("Response loss or duplication between transport stages")
    result = dict(log=str(path), sha256=hashlib.sha256(path.read_bytes()).hexdigest(),
                  offchip_transactions=traffic, payloads=len(outputs))
    for stage, records in events.items():
        within, boundary = [], []
        for a, b in zip(records, records[1:]):
            (within if a["owner"] == b["owner"] and a["vp"] == b["vp"] and b["idx"] == a["idx"] + 1
             else boundary).append(b["cycle"] - a["cycle"])
        span = records[-1]["cycle"] - records[0]["cycle"] + 1 if records else 0
        result[stage.lower()] = dict(payloads=len(records), span=span,
                                    tiles_per_cycle=len(records)/span if span else None,
                                    within_page_spacing=histogram(within),
                                    page_boundary_spacing=histogram(boundary))
    result["transport_latency"] = histogram(
        b["cycle"] - a["cycle"] for a,b in zip(events["SERVE"], events["ARRIVE"]))
    extent = len(outputs) // 8 if repeated else len(outputs)
    for label, records in (("local_output", [(c, t) for c, t in outputs if t % extent not in served]),
                           ("remote_output", [(c, t) for c, t in outputs if t % extent in served])):
        span = records[-1][0] - records[0][0] + 1 if records else 0
        result[label] = dict(payloads=len(records), span=span,
                             tiles_per_cycle=len(records)/span if span else None,
                             spacing=histogram(b[0]-a[0] for a, b in zip(records, records[1:])))
    result["per_pass"] = []
    for iteration in range(8 if repeated else 1):
        values = [(c,t) for c,t in outputs if t // extent == iteration]
        remote = [(c,t) for c,t in values if t % extent in served]
        result["per_pass"].append(dict(iteration=iteration,
            payloads=len(values), span=values[-1][0]-values[0][0]+1,
            tiles_per_cycle=len(values)/(values[-1][0]-values[0][0]+1),
            remote_payloads=len(remote),
            remote_span=remote[-1][0]-remote[0][0]+1 if remote else 0,
            remote_tiles_per_cycle=len(remote)/(remote[-1][0]-remote[0][0]+1) if remote else None))
    result["per_owner"] = {}
    for owner in sorted({e["owner"] for e in events["ARRIVE"]}):
        within, boundary, latency = [], [], []
        for a,b in zip(events["ARRIVE"], events["ARRIVE"][1:]):
            if a["owner"] == b["owner"] == owner:
                (within if a["vp"] == b["vp"] and b["idx"] == a["idx"]+1 else boundary).append(b["cycle"]-a["cycle"])
        for a,b in zip(events["SERVE"], events["ARRIVE"]):
            if b["owner"] == owner: latency.append(b["cycle"]-a["cycle"])
        result["per_owner"][str(owner)] = dict(within_page_spacing=histogram(within),
            page_boundary_spacing=histogram(boundary), transport_latency=histogram(latency))
    result["mode"] = re.findall(r"PROFILE MODE mesh=(\d+) local=(\d+)", text)
    result["background"] = [dict(sent=int(a), received=int(b)) for a,b in re.findall(
        r"PROFILE BACKGROUND sent=(\d+) received=(\d+)", text)]
    return result


if __name__ == "__main__":
    print(json.dumps([analyze(Path(p)) for p in sys.argv[1:]], indent=2))

#!/usr/bin/env python3
"""
Analyze reconfiguration protocol between Preemption Table (0,0) and CUs.

Protocol per (stream_id, compute_type, physical_port):
  Frame 0 (PT->CU):       [Inner]*, [Data]*, Divider
  Then repeating:
    Frame 2k+1 (CU->PT):  [State if port==0], [Inner]*, [Data]*, Divider
    Frame 2k+2 (PT->CU):  [State if port==0], [Inner]*, [Data]*, Divider

Tag_Request, Tag_Terminate, Tag_Unblock are ignored for protocol checking.
"""

import re
import sys
from collections import defaultdict, deque, Counter
from dataclasses import dataclass

INPUT = "tmp.txt"
EXCLUDE_CC = {"1229782938247303441"}
SKIP_TAGS = {"Tag_Request", "Tag_Terminate", "Tag_Unblock"}
PT = (0, 0)

SEND_RE = re.compile(
    r'\[CC:\s+(\d+)\] CU -> VC Interconnect \[Port\s+(\d+)\] '
    r'\((\d+),\s*(\d+)\) to \((\d+),\s*(\d+)\): Flit: (.*)')
RECV_RE = re.compile(
    r'\[CC:\s+(\d+)\] VC Interconnect -> CU \[Port\s+(\d+)\] '
    r'\((\d+),\s*(\d+)\) to \((\d+),\s*(\d+)\): Flit: (.*)')
TAG_RE = re.compile(r'body: tagged (Tag_\w+)')
GID_RE = re.compile(
    r'GlobalPortID \{ sid: StreamID \{ id:\s+(\d+), compute_type: (\w+) \}, pid:\s+(\d+) \}')


@dataclass
class M:
    cc: int
    ln: int
    ic: str        # "send" (CU->IC) | "recv" (IC->CU)
    port: int
    src: tuple     # original sender
    dst: tuple     # intended receiver
    tag: str
    sid: int
    ctype: str
    pid: int
    flit: str

    @property
    def pt_dir(self):
        if self.ic == "send" and self.src == PT:
            return "PT_SEND"
        if self.ic == "recv" and self.dst == PT:
            return "PT_RECV"
        if self.ic == "send" and self.dst == PT:
            return "CU_SEND"
        if self.ic == "recv" and self.src == PT:
            return "CU_RECV"
        return None


def parse():
    msgs = []
    with open(INPUT) as f:
        for ln, raw in enumerate(f, 1):
            line = raw.rstrip()
            m = SEND_RE.search(line)
            if m:
                cc = m.group(1)
                if cc in EXCLUDE_CC:
                    continue
                src = (int(m.group(3)), int(m.group(4)))
                dst = (int(m.group(5)), int(m.group(6)))
                if src != PT and dst != PT:
                    continue
                flit = m.group(7)
                ic = "send"
                port = int(m.group(2))
            else:
                m = RECV_RE.search(line)
                if not m:
                    continue
                cc = m.group(1)
                if cc in EXCLUDE_CC:
                    continue
                local = (int(m.group(3)), int(m.group(4)))
                remote = (int(m.group(5)), int(m.group(6)))
                if local != PT and remote != PT:
                    continue
                src, dst = local, remote
                flit = m.group(7)
                ic = "recv"
                port = int(m.group(2))

            t = TAG_RE.search(flit)
            g = GID_RE.search(flit)
            if not (t and g):
                continue

            msgs.append(M(
                cc=int(cc), ln=ln, ic=ic, port=port,
                src=src, dst=dst, tag=t.group(1),
                sid=int(g.group(1)), ctype=g.group(2), pid=int(g.group(3)),
                flit=flit))
    return msgs


def _tag_short(t):
    return t.replace("Tag_", "")


def _summarize(tags):
    c = Counter(tags)
    parts = []
    for t in ["Tag_State", "Tag_Inner", "Tag_Data", "Tag_Divider", "Tag_Printer"]:
        if c[t]:
            parts.append(f"{_tag_short(t)}x{c[t]}")
    return " ".join(parts) if parts else "(empty)"


def _check_frame(tags, port, frame_idx):
    """Validate: [State?] [Inner]* [Data]* Divider"""
    errs = []
    if not tags:
        return ["empty frame"]

    st = "START"
    for i, t in enumerate(tags):
        if t == "Tag_State":
            if st != "START":
                errs.append(f"State at pos {i} (expected at start, state={st})")
            if port != 0:
                errs.append(f"State on port={port} (only expected on port=0)")
            if frame_idx == 0:
                errs.append("State in initial frame (frame 0)")
            st = "POST_STATE"
        elif t == "Tag_Inner":
            if st not in ("START", "POST_STATE", "INNER"):
                errs.append(f"Inner at pos {i} after {st}")
            st = "INNER"
        elif t == "Tag_Data":
            if st not in ("START", "POST_STATE", "INNER", "DATA"):
                errs.append(f"Data at pos {i} after {st}")
            st = "DATA"
        elif t == "Tag_Divider":
            if i != len(tags) - 1:
                errs.append(f"Divider at pos {i}, not last (len={len(tags)})")
            st = "DONE"
        elif t == "Tag_Printer":
            pass
        else:
            errs.append(f"Unexpected tag {t} at pos {i}")

    if tags[-1] != "Tag_Divider":
        errs.append(f"frame ends with {_tag_short(tags[-1])}, not Divider")

    return errs


def check_protocol(msgs):
    groups = defaultdict(list)
    for m in msgs:
        if m.tag in SKIP_TAGS:
            continue
        d = m.pt_dir
        if d in ("PT_SEND", "PT_RECV"):
            groups[(m.sid, m.ctype, m.port)].append(m)

    print("=" * 80)
    print("PROTOCOL ANALYSIS (from PT perspective, grouped by physical port)")
    print("=" * 80)

    all_violations = []
    end_states = {}

    for key in sorted(groups):
        sid, ctype, port = key
        seq = sorted(groups[key], key=lambda m: (m.cc, m.ln))
        print(f"\n--- Stream {sid}/{ctype} port={port}  ({len(seq)} protocol msgs) ---")

        frames = []
        cur_dir = None
        cur_msgs = []
        cur_remote = None

        for m in seq:
            d = m.pt_dir
            remote = m.dst if d == "PT_SEND" else m.src

            if cur_dir is None:
                cur_dir = d
                cur_remote = remote

            if d != cur_dir:
                if cur_msgs:
                    frames.append((cur_dir, cur_remote, cur_msgs))
                cur_dir = d
                cur_remote = remote
                cur_msgs = []

            cur_msgs.append(m)

            if m.tag == "Tag_Divider":
                frames.append((cur_dir, cur_remote, cur_msgs))
                cur_dir = None
                cur_remote = None
                cur_msgs = []

        if cur_msgs:
            frames.append((cur_dir, cur_remote, cur_msgs))

        violations = []
        expected = "PT_SEND"

        for i, (d, remote, fmsgs) in enumerate(frames):
            tags = [m.tag for m in fmsgs]
            complete = bool(tags) and tags[-1] == "Tag_Divider"
            arrow = f"->{remote}" if d == "PT_SEND" else f"<-{remote}"
            label = f"F{i}({_tag_short(d)} {arrow})"
            cc_range = f"CC {fmsgs[0].cc}-{fmsgs[-1].cc}"

            if d != expected:
                violations.append(
                    f"{label}: expected {expected}, got {d} [{cc_range}]")

            fv = _check_frame(tags, port, i)
            for v in fv:
                violations.append(f"{label}: {v}")

            expected = "PT_RECV" if d == "PT_SEND" else "PT_SEND"
            print(f"  {label}: {_summarize(tags):30s} {cc_range:20s} complete={complete}")

        for v in violations:
            print(f"  !! VIOLATION: {v}")
            all_violations.append((key, v))

        if not violations:
            print("  OK")

        if frames:
            d, remote, fmsgs = frames[-1]
            complete = bool(fmsgs) and fmsgs[-1].tag == "Tag_Divider"
            if complete:
                where = f"CU {remote}" if d == "PT_SEND" else "PT (0,0)"
            else:
                where = f"INCOMPLETE {d} frame, partially at {remote}"
            end_states[key] = where

    return all_violations, end_states


def check_ic_transit(msgs):
    print("\n" + "=" * 80)
    print("IC TRANSIT ANALYSIS")
    print("=" * 80)

    queues = defaultdict(deque)
    sent = delivered = 0
    warnings = []

    for m in msgs:
        key = (m.src, m.dst, m.port)
        if m.ic == "send":
            queues[key].append(m)
            sent += 1
        else:
            if queues[key]:
                queues[key].popleft()
                delivered += 1
            else:
                warnings.append(
                    f"  CC {m.cc}: recv {m.dst}<-{m.src} port {m.port} "
                    f"[{_tag_short(m.tag)} sid={m.sid}/{m.ctype} pid={m.pid}] — no matching send!")

    stuck_total = 0
    stuck_msgs = []
    for key, q in sorted(queues.items()):
        if not q:
            continue
        src, dst, port = key
        print(f"\n  STUCK in IC: {src} -> {dst} port {port}: {len(q)} messages")
        for m in q:
            print(f"    CC {m.cc}: {_tag_short(m.tag):12s} sid={m.sid}/{m.ctype} pid={m.pid}")
            stuck_msgs.append(m)
        stuck_total += len(q)

    if warnings:
        print(f"\n  UNMATCHED receives ({len(warnings)}):")
        for w in warnings:
            print(w)

    print(f"\n  Totals: {sent} sent, {delivered} delivered, "
          f"{stuck_total} stuck, {len(warnings)} unmatched recvs")
    return stuck_total, stuck_msgs, warnings


def print_end_state(end_states, stuck_msgs):
    print("\n" + "=" * 80)
    print("END STATE: Where is data at end of simulation?")
    print("=" * 80)

    for key in sorted(end_states):
        sid, ctype, port = key
        print(f"  Stream {sid}/{ctype} port={port}: {end_states[key]}")

    if stuck_msgs:
        print("\n  Messages still in transit (IC):")
        by_route = defaultdict(list)
        for m in stuck_msgs:
            by_route[(m.src, m.dst)].append(m)
        for route in sorted(by_route):
            src, dst = route
            ms = by_route[route]
            tags = [m.tag for m in ms]
            sids = set((m.sid, m.ctype) for m in ms)
            print(f"    {src} -> {dst}: {len(ms)} msgs ({_summarize(tags)}) "
                  f"streams: {sids}")


def main():
    print(f"Parsing {INPUT} ...")
    msgs = parse()
    print(f"Found {len(msgs)} messages involving PT (0,0)")
    print(f"  (excluding CC={list(EXCLUDE_CC)})")

    violations, end_states = check_protocol(msgs)
    stuck, stuck_msgs, unmatched = check_ic_transit(msgs)
    print_end_state(end_states, stuck_msgs)

    print("\n" + "=" * 80)
    print("SUMMARY")
    print("=" * 80)
    if violations:
        print(f"  {len(violations)} protocol violation(s)!")
        for key, v in violations:
            sid, ctype, port = key
            print(f"    Stream {sid}/{ctype} port={port}: {v}")
    else:
        print("  No protocol violations.")
    if stuck:
        print(f"  {stuck} message(s) stuck in IC!")
    else:
        print("  No messages stuck in IC.")
    if unmatched:
        print(f"  {len(unmatched)} unmatched receive(s) (recv without prior send).")
    else:
        print("  All receives matched to sends.")


if __name__ == "__main__":
    main()

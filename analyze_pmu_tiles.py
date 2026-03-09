#!/usr/bin/env python3
"""
Analyze Tag_Data/Tag_Tile traffic for PMU streams through the VC Interconnect.

For each PMU stream ID (excluding (0,0) endpoints), verifies:
 1. IC transit correctness: tiles entering the IC match tiles exiting (FIFO order, content)
 2. Per-stream tile content: values, sequentiality, duplicates, gaps
 3. Per-stream in vs out balance: tiles delivered TO the PMU vs sent FROM the PMU
"""

import re
import sys
from collections import defaultdict, Counter
from dataclasses import dataclass

INPUT = "tmp.txt"
EXCLUDE_CC = {"1229782938247303441"}

SEND_RE = re.compile(
    r'\[CC:\s+(\d+)\] CU -> VC Interconnect \[Port\s+(\d+)\] '
    r'\((\d+),\s*(\d+)\) to \((\d+),\s*(\d+)\): Flit: (.*)')
RECV_RE = re.compile(
    r'\[CC:\s+(\d+)\] VC Interconnect -> CU \[Port\s+(\d+)\] '
    r'\((\d+),\s*(\d+)\) to \((\d+),\s*(\d+)\): Flit: (.*)')
GID_RE = re.compile(
    r'GlobalPortID \{ sid: StreamID \{ id:\s+(\d+), compute_type: (\w+) \}, pid:\s+(\d+) \}')
TILE_RE = re.compile(r"tagged Tag_Tile (.*?)>")


@dataclass
class TileMsg:
    cycle: int
    line: int
    ic_dir: str     # 'send' (CU->IC) or 'recv' (IC->CU)
    port: int
    src: tuple
    dst: tuple
    stream_id: int
    pid: int
    tile_raw: str   # full tag_tile content after "tagged Tag_Tile "
    tile_hex: int   # parsed hex data value


def parse_tile_hex(tile_raw):
    parts = tile_raw.split(",")
    h = parts[0].strip()
    if h.startswith("'h"):
        return int(h[2:], 16)
    return -1


def parse():
    msgs = []
    with open(INPUT) as f:
        for ln, raw in enumerate(f, 1):
            if "Tag_Data" not in raw or "Tag_Tile" not in raw:
                continue
            m = SEND_RE.search(raw)
            ic_dir = "send"
            if not m:
                m = RECV_RE.search(raw)
                ic_dir = "recv"
            if not m:
                continue

            cc = m.group(1)
            if cc in EXCLUDE_CC:
                continue

            src = (int(m.group(3)), int(m.group(4)))
            dst = (int(m.group(5)), int(m.group(6)))

            if src == (0, 0) or dst == (0, 0):
                continue

            flit = m.group(7)
            gid = GID_RE.search(flit)
            if not gid or gid.group(2) != "ComputeType_PMU":
                continue

            tile = TILE_RE.search(flit)
            if not tile:
                continue

            tile_raw = tile.group(1).strip()
            msgs.append(TileMsg(
                cycle=int(cc), line=ln, ic_dir=ic_dir,
                port=int(m.group(2)),
                src=src, dst=dst,
                stream_id=int(gid.group(1)),
                pid=int(gid.group(3)),
                tile_raw=tile_raw,
                tile_hex=parse_tile_hex(tile_raw),
            ))
    return msgs


def check_ic_transit(msgs):
    """Verify that tiles entering the IC match tiles exiting, preserving order and content."""
    print("=" * 80)
    print("IC TRANSIT: Does the interconnect preserve Tag_Data tile content?")
    print("=" * 80)

    by_route = defaultdict(lambda: {"send": [], "recv": []})
    for m in msgs:
        key = (m.src, m.dst, m.port, m.stream_id)
        by_route[key][m.ic_dir].append(m)

    total_ok = 0
    total_fail = 0

    for key in sorted(by_route):
        src, dst, port, sid = key
        sends = sorted(by_route[key]["send"], key=lambda m: m.cycle)
        recvs = sorted(by_route[key]["recv"], key=lambda m: m.cycle)

        count_ok = len(sends) == len(recvs)
        content_mismatches = []

        for i, (s, r) in enumerate(zip(sends, recvs)):
            if s.tile_raw != r.tile_raw:
                content_mismatches.append((i, s, r))

        if count_ok and not content_mismatches:
            total_ok += 1
            print(f"  {src} -> {dst} port={port} stream={sid}: "
                  f"OK ({len(sends)} tiles, content matches)")
        else:
            total_fail += 1
            print(f"  {src} -> {dst} port={port} stream={sid}: FAIL")
            if not count_ok:
                print(f"    Count mismatch: {len(sends)} sent, {len(recvs)} received")
                if len(sends) > len(recvs):
                    stuck = sends[len(recvs):]
                    print(f"    {len(stuck)} tiles stuck in IC:")
                    for s in stuck[:5]:
                        print(f"      CC {s.cycle}: val={s.tile_hex}")
            for i, s, r in content_mismatches[:5]:
                print(f"    Content mismatch at pos {i}:")
                print(f"      SEND CC {s.cycle}: {s.tile_raw}")
                print(f"      RECV CC {r.cycle}: {r.tile_raw}")

    print(f"\n  Summary: {total_ok} routes OK, {total_fail} routes FAILED")
    return total_fail == 0


def check_stream_tiles(msgs):
    """For each stream, analyze the tile values delivered (RECV only to avoid double-counting)."""
    print("\n" + "=" * 80)
    print("PER-STREAM TILE ANALYSIS (delivered tiles only)")
    print("=" * 80)

    by_stream = defaultdict(list)
    for m in msgs:
        if m.ic_dir == "recv":
            by_stream[m.stream_id].append(m)

    for sid in sorted(by_stream):
        tiles = sorted(by_stream[sid], key=lambda m: m.cycle)
        hex_vals = [t.tile_hex for t in tiles]

        by_route = defaultdict(list)
        for t in tiles:
            by_route[(t.src, t.dst)].append(t)

        print(f"\n--- Stream {sid} ({len(tiles)} tiles delivered) ---")

        for (s, d) in sorted(by_route):
            rtiles = by_route[(s, d)]
            vals = [t.tile_hex for t in rtiles]
            is_seq = vals == list(range(vals[0], vals[0] + len(vals)))
            print(f"  {s} -> {d}: {len(vals)} tiles, "
                  f"values [{vals[0]}..{vals[-1]}] "
                  f"{'sequential' if is_seq else 'NOT sequential'}")
            if not is_seq:
                expected = list(range(vals[0], vals[0] + len(vals)))
                for i, (got, exp) in enumerate(zip(vals, expected)):
                    if got != exp:
                        print(f"    First break at pos {i}: expected {exp}, got {got}")
                        break
                counts = Counter(vals)
                dups = {v: c for v, c in counts.items() if c > 1}
                if dups:
                    print(f"    Duplicates: {dups}")

        if len(hex_vals) > 0:
            counts = Counter(hex_vals)
            dups = {v: c for v, c in counts.items() if c > 1}
            missing = set(range(min(hex_vals), max(hex_vals) + 1)) - set(hex_vals)
            print(f"  Overall range: [{min(hex_vals)}..{max(hex_vals)}], "
                  f"{len(hex_vals)} tiles")
            if dups:
                print(f"  DUPLICATES across routes: {dups}")
            if missing:
                print(f"  MISSING values in range: {sorted(missing)[:20]}"
                      f"{'...' if len(missing) > 20 else ''}")
            if not dups and not missing and hex_vals == list(range(min(hex_vals), max(hex_vals) + 1)):
                print(f"  Global sequence check: OK (all values {min(hex_vals)}..{max(hex_vals)} present, in order)")
            elif not dups and not missing:
                print(f"  Global value check: all values present, but order differs across routes")


def _fmt_val_seq(vals, max_show=40):
    """Format a value sequence showing runs concisely."""
    if not vals:
        return "(empty)"
    if len(vals) <= max_show:
        return str(vals)
    return f"{vals[:max_show]}... ({len(vals)} total)"


def _check_ordering(vals):
    """Check if values are strictly increasing (in order)."""
    inversions = []
    for i in range(1, len(vals)):
        if vals[i] <= vals[i - 1]:
            inversions.append((i, vals[i - 1], vals[i]))
    return inversions


def check_pmu_in_out(msgs):
    """
    For each PMU X, compare tiles going IN (stream X) vs coming OUT (stream X+1).

    PMU X receives data on stream X and outputs on stream X+1.
    Using delivered tiles only (RECV/ic_dir='recv') to avoid double-counting.
    """
    print("\n" + "=" * 80)
    print("PMU DATA CONSERVATION: input (stream X) vs output (stream X+1)")
    print("=" * 80)

    by_stream = defaultdict(list)
    for m in msgs:
        if m.ic_dir == "recv":
            by_stream[m.stream_id].append(m)

    max_sid = max(by_stream.keys()) if by_stream else 0

    for pmu_id in range(max_sid + 1):
        in_tiles = sorted(by_stream.get(pmu_id, []), key=lambda m: m.cycle)
        out_tiles = sorted(by_stream.get(pmu_id + 1, []), key=lambda m: m.cycle)

        in_vals = [m.tile_hex for m in in_tiles]
        out_vals = [m.tile_hex for m in out_tiles]

        in_set = set(in_vals)
        out_set = set(out_vals)

        in_by_route = defaultdict(list)
        out_by_route = defaultdict(list)
        for m in in_tiles:
            in_by_route[(m.src, m.dst)].append(m)
        for m in out_tiles:
            out_by_route[(m.src, m.dst)].append(m)

        print(f"\n{'='*70}")
        print(f"  PMU {pmu_id} (in=stream {pmu_id}, out=stream {pmu_id + 1})")
        print(f"{'='*70}")

        print(f"\n  IN ({len(in_vals)} tiles):")
        for (s, d) in sorted(in_by_route):
            rtiles = in_by_route[(s, d)]
            rvals = [t.tile_hex for t in rtiles]
            inv = _check_ordering(rvals)
            cc_range = f"CC {rtiles[0].cycle}-{rtiles[-1].cycle}"
            print(f"    {s} -> {d}: {len(rvals)} tiles {cc_range}")
            print(f"      values: {_fmt_val_seq(rvals)}")
            if inv:
                print(f"      ORDER VIOLATIONS ({len(inv)}):")
                for pos, prev, cur in inv[:5]:
                    print(f"        pos {pos}: {prev} -> {cur} (not increasing)")
            else:
                print(f"      order: OK (strictly increasing)")

        in_inv = _check_ordering(in_vals)
        if len(in_by_route) > 1:
            print(f"    Overall in-order (across routes, by cycle): "
                  f"{'OK' if not in_inv else f'{len(in_inv)} inversions'}")
            if in_inv:
                for pos, prev, cur in in_inv[:5]:
                    print(f"      pos {pos}: {prev} -> {cur}")

        print(f"\n  OUT ({len(out_vals)} tiles):")
        for (s, d) in sorted(out_by_route):
            rtiles = out_by_route[(s, d)]
            rvals = [t.tile_hex for t in rtiles]
            inv = _check_ordering(rvals)
            cc_range = f"CC {rtiles[0].cycle}-{rtiles[-1].cycle}"
            print(f"    {s} -> {d}: {len(rvals)} tiles {cc_range}")
            print(f"      values: {_fmt_val_seq(rvals)}")
            if inv:
                print(f"      ORDER VIOLATIONS ({len(inv)}):")
                for pos, prev, cur in inv[:5]:
                    print(f"        pos {pos}: {prev} -> {cur} (not increasing)")
            else:
                print(f"      order: OK (strictly increasing)")

        out_inv = _check_ordering(out_vals)
        if len(out_by_route) > 1:
            print(f"    Overall out-order (across routes, by cycle): "
                  f"{'OK' if not out_inv else f'{len(out_inv)} inversions'}")
            if out_inv:
                for pos, prev, cur in out_inv[:5]:
                    print(f"      pos {pos}: {prev} -> {cur}")

        if not in_vals:
            print(f"\n  SKIP: no input tiles")
            continue
        if not out_vals:
            print(f"\n  RESULT: {len(in_vals)} tiles in, 0 tiles out "
                  f"(all data still in PMU)")
            continue

        in_only = sorted(in_set - out_set)
        out_only = sorted(out_set - in_set)

        in_counts = Counter(in_vals)
        out_counts = Counter(out_vals)
        dup_in = {v: c for v, c in sorted(in_counts.items()) if c > 1}
        dup_out = {v: c for v, c in sorted(out_counts.items()) if c > 1}

        print(f"\n  DATA CHECK:")
        if in_set == out_set and len(in_vals) == len(out_vals) and not dup_in and not dup_out:
            print(f"    OK — same {len(in_vals)} tile values in and out")
        else:
            print(f"    Count: {len(in_vals)} in vs {len(out_vals)} out")
            if len(in_vals) != len(out_vals):
                print(f"    Delta: {len(in_vals) - len(out_vals)} tiles "
                      f"{'still in PMU or lost' if len(in_vals) > len(out_vals) else 'EXTRA!'}")
            if in_only:
                print(f"    In but NOT out ({len(in_only)}): {in_only}")
            if out_only:
                print(f"    Out but NOT in ({len(out_only)}): {out_only}")
                for v in out_only:
                    for (s, d), rtiles in out_by_route.items():
                        for t in rtiles:
                            if t.tile_hex == v:
                                print(f"      value {v} appeared on route {s}->{d} "
                                      f"at CC {t.cycle} (line {t.line})")
            if dup_in:
                print(f"    Duplicates in INPUT: {dup_in}")
            if dup_out:
                print(f"    Duplicates in OUTPUT: {dup_out}")
                for v, c in dup_out.items():
                    occurrences = []
                    for (s, d), rtiles in out_by_route.items():
                        for t in rtiles:
                            if t.tile_hex == v:
                                occurrences.append(f"{s}->{d} CC {t.cycle}")
                    print(f"      value {v} (x{c}): {', '.join(occurrences)}")


def main():
    print(f"Parsing {INPUT} for non-(0,0) Tag_Data/Tag_Tile PMU traffic...\n")
    msgs = parse()
    sends = sum(1 for m in msgs if m.ic_dir == "send")
    recvs = sum(1 for m in msgs if m.ic_dir == "recv")
    print(f"Found {len(msgs)} messages ({sends} sends, {recvs} receives)\n")

    check_ic_transit(msgs)
    check_stream_tiles(msgs)
    check_pmu_in_out(msgs)

    print("\n" + "=" * 80)
    print("DONE")
    print("=" * 80)


if __name__ == "__main__":
    main()

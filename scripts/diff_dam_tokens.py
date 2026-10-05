#!/usr/bin/env python3
"""Find where two DAM runs of the same design first disagree about stop tokens.

    scripts/diff_dam_tokens.py <run-dir-A> <run-dir-B>

Each argument is a `hwsim/dam/run-*` directory. Both runs must be of the same
design and program -- typically the same placement under two memory backends
(`--cache-memory` against the plain PMU), which is what makes a divergence
attributable to the backend rather than to the schedule.

Why this works without instrumenting anything: every node already logs each
flit it moves, including the tile's `(st, t_st)` pair. Group those records by
channel -- (label, port, src, dst, stream id, compute type, pid) -- and compare
the two runs' ordered sequences per channel. Cycle numbers are NOT compared,
because the two runs have different timing; only the ORDER within a channel is.

The earliest divergence names the tile that produced it. If every channel
feeding that tile is present in both runs and agrees, the fault is in that tile
and not upstream of it -- which is the part that is hard to establish any other
way, because a wrong stop level stays individually legal and travels several
hops before anything rejects it. Both of the CachePMU stop-token bugs on
`feat/cache-backend-parity` (73a525a5, 4c15654a) were localized this way, each
to a single unit, from logs alone.

Caveats worth knowing:

- Intra-group traffic (a PMU and the CU/MUs in its own group) never reaches the
  interconnect and so is invisible here. A divergence therefore localizes to a
  GROUP; within it, the PMU is the only backend-dependent unit.
- Exact channel sets and sequence lengths are required. Empty logs and
  truncated runs fail; matching prefixes alone are not parity.
- This checks logged channel traffic, not independent program completion.
  Require successful completion reports as well.
- Tile payloads are ignored. Under DAM_MOCK_TENSOR_READS they are synthesized
  anyway; the stop tokens are the real signal.
"""
import collections
import glob
import os
import re
import sys

# Tiles AND refs. Comparing only tiles is not enough: a backend can carry every
# tile's stop tokens correctly and still publish a different NUMBER of refs for
# the same work, which changes how many chunk boundaries the consumer sees. That
# is a divergence in its own right and it hid behind a tile-only comparison
# here. Refs are matched on their (st, t_st) and dealloc bit, not the pointer
# payload, which is an address and legitimately differs between backends.
REC = re.compile(
    r"\[CC:\s*(\d+)\]\s*(.*?)\s*\[Port\s*(\d+)\]\s*\((\d+),\s*(\d+)\)\s*to\s*\((\d+),\s*(\d+)\).*?"
    r"(?:Tag_Tile\s*'h[0-9a-fA-F]+|Tag_Ref\s*<'h[0-9a-fA-F]+,(True|False)>),\s*(\d+),\s*(\d+)>.*?"
    r"sid:\s*StreamID\s*\{\s*id:\s*(\d+),\s*compute_type:\s*(\w+)\s*\},\s*pid:\s*(\d+)")


# End tokens carry no stop levels, but are part of each channel's ordering
# contract. A missing terminator must not look like complete stream parity.
END_REC = re.compile(
    r"\[CC:\s*(\d+)\]\s*(.*?)\s*\[Port\s*(\d+)\]\s*\((\d+),\s*(\d+)\)\s*to\s*\((\d+),\s*(\d+)\).*?"
    r"Tag_EndToken.*?sid:\s*StreamID\s*\{\s*id:\s*(\d+),\s*compute_type:\s*(\w+)\s*\},\s*pid:\s*(\d+)")


def load(run_dir):
    """channel key -> [(cycle, kind, st, t_st)] in cycle order."""
    chans = collections.defaultdict(list)
    for path in glob.glob(os.path.join(run_dir, "chip_*.log")):
        for line in open(path, errors="replace"):
            m = REC.search(line)
            if m:
                cc, label, port, sx, sy, dx, dy, dealloc, st, tst, sid, ct, pid = m.groups()
                kind = "tile" if dealloc is None else f"ref{dealloc}"
            else:
                m = END_REC.search(line)
                if not m:
                    continue
                cc, label, port, sx, sy, dx, dy, sid, ct, pid = m.groups()
                kind, st, tst = "end", 0, 0
            key = (label.strip(), int(port), (int(sx), int(sy)),
                   (int(dx), int(dy)), int(sid), ct, int(pid))
            chans[key].append((int(cc), kind, int(st), int(tst)))
    for v in chans.values():
        v.sort()
    return chans


def main(argv):
    if len(argv) != 3:
        print(__doc__)
        return 2
    a, b = load(argv[1]), load(argv[2])
    common = set(a) & set(b)
    print(f"A channels={len(a)}  B channels={len(b)}  common={len(common)}")

    if not a or not b:
        print("ERROR: no parsed channels in one or both runs")
        return 2
    missing = set(a) ^ set(b)
    lengths = [key for key in common if len(a[key]) != len(b[key])]
    print(f"unmatched channels: {len(missing)}; unequal lengths: {len(lengths)}")
    for key in sorted(missing)[:10]:
        print(f"channel only in {'A' if key in a else 'B'}: {key}")
    for key in sorted(lengths)[:10]:
        print(f"length mismatch A={len(a[key])} B={len(b[key])}: {key}")
    rows = []
    for key in common:
        sa = [(k, st, t) for _, k, st, t in a[key]]
        sb = [(k, st, t) for _, k, st, t in b[key]]
        for i in range(min(len(sa), len(sb))):
            if sa[i] != sb[i]:
                rows.append((a[key][i][0], i, key, sa[i], sb[i]))
                break
    rows.sort()

    print(f"diverging channels: {len(rows)}\n")
    for cc, i, key, va, vb in rows[:25]:
        label, port, src, dst, sid, ct, pid = key
        print(f"cc={cc:>7} idx={i:<4} {src}->{dst} Port{port} "
              f"sid={sid}/{ct} pid={pid}")
        print(f"          A(kind,st,t_st)={va}   B={vb}   [{label}]")
    if not rows and not missing and not lengths:
        print("identical complete logged channel sequences (payloads not compared)")
    return 1 if rows or missing or lengths else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

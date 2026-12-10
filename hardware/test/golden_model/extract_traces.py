#!/usr/bin/env python3
"""Extract FAITHFUL per-stream tile traces from a tiny_linear simulation log.

We read the interconnect *delivery* events ("VC Interconnect -> CU") which are
the ordered, exactly-once flits a destination PMU actually consumes. This is the
authoritative source for a stream's tile sequence (data, st, et, t_st) -- unlike
"CU -> VC" which retransmits until acked.

Why this script exists: the previous test/c10_trace.hex captured st=0 for nearly
every tile (a broken capture), which made the config_12 replay unfaithful. This
recreates the traces correctly so downstream isolation tests are trustworthy.

Output line format matches accum_oracle.py load_trace():
  scalar[15:0] st[7:0] et[7:0] t_st[7:0]  (10 hex digits)
"""
import re
import sys

# Tag_Tile 'h<data>, <st>,'h<et>, <t_st>>
TILE_RE = re.compile(r"Tag_Tile 'h([0-9a-fA-F]+), (\d+),'h([0-9a-fA-F]+), (\d+)>")


def extract(log_path, src, dst, sid, pid):
    """src/dst are (x,y) tuples; sid is StreamID.id; pid is port id."""
    deliver = f"VC Interconnect -> CU"
    route = f"({src[0]}, {src[1]}) to ({dst[0]}, {dst[1]})"
    sid_pat = f"sid: StreamID {{ id: {sid:>5}, compute_type: ComputeType_PMU }}, pid: {pid} }}"
    out = []
    with open(log_path) as f:
        for line in f:
            if deliver not in line or route not in line or sid_pat not in line:
                continue
            m = TILE_RE.search(line)
            if not m:
                continue
            data = int(m.group(1), 16) & 0xFFFF
            st = int(m.group(2))
            et = int(m.group(3), 16)
            t_st = int(m.group(4))
            out.append((data, st, et, t_st))
    return out


def write_trace(path, tiles):
    with open(path, "w") as f:
        for (data, st, et, t_st) in tiles:
            w = ((data & 0xFFFF) << 24) | ((st & 0xFF) << 16) | ((et & 0xFF) << 8) | (t_st & 0xFF)
            f.write(f"{w:010x}\n")


def main():
    log = sys.argv[1] if len(sys.argv) > 1 else "tiny_linear10.txt"

    # config_10 (chip 5,4) -> config_12 (chip 5,2), stream sid6 pid2
    c10 = extract(log, (5, 4), (5, 2), 6, 2)
    write_trace("test/c10_trace.hex", c10)
    print(f"c10_trace.hex: {len(c10)} tiles  et@={[i for i,t in enumerate(c10) if t[2]==1]}")

    # config_11 (chip 3,6) -> config_13 (chip 3,2), stream sid7 pid3
    c11 = extract(log, (3, 6), (3, 2), 7, 3)
    write_trace("test/c11_trace.hex", c11)
    print(f"c11_trace.hex: {len(c11)} tiles  et@={[i for i,t in enumerate(c11) if t[2]==1]}")


if __name__ == "__main__":
    main()

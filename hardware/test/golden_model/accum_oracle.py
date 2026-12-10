#!/usr/bin/env python3
"""Faithful port of buffer.rs accum_ingest + force_drain_accum_on_close.

This is our ORACLE for what a BufferNode accumulator MUST do. Read it next to
hwsim-df/buffer.rs (fn accum_ingest, fn force_drain_accum_on_close) and confirm
they match line-for-line. We then run it on a captured input trace to get the
EXACT expected output (count, stop tokens, end token) and compare to the BSV
PMU. No hand-derived expectations.

ACCUM_RANK CONVENTION (important):
  The downtiler emits ONE accum_rank value per Bufferize node and BOTH
  consumers (buffer.rs dfsim and the BSV PMU) read it directly, so they must
  interpret it identically: drain at st >= max(ar-1, 1), sub-piece rewind at
  st >= drain_at-1 (buffer.rs accum_ingest). The BSV PMU's npDrain/npSub
  mirror exactly this since the op_accum off-by-one fix; to model a BSV PMU
  with this oracle, pass the config accum_rank UNCHANGED as `ar`.
  (Historically BSV drained at st >= ar, one level higher than dfsim, and
  this oracle was invoked at BSV_ar + 1 to compensate. That convention is
  gone: same value in, same behavior out.)

Trace format (test/c10_trace.hex): one tile per line, 10 hex digits =
  scalar[15:0] st[7:0] et[7:0] t_st[7:0]
"""
import sys


class TaggedTile:
    __slots__ = ("data", "st", "et", "t_st")

    def __init__(self, data, st, et, t_st):
        self.data = data
        self.st = st
        self.et = et
        self.t_st = t_st


class AccumOracle:
    def __init__(self, accum_rank, accum_reduces_t_st_level):
        self.ar = accum_rank
        self.reduces_t_st = accum_reduces_t_st_level
        self.accum_buf = []          # list[TaggedTile]
        self.accum_pos = 0
        self.out = []                # finalized chunks (flattened tiles)

    # buffer.rs: fn accum_ingest
    def accum_ingest(self, t):
        ar = self.ar
        eff = max(ar - 1, 0)
        drain_at = 1 if eff == 0 else eff
        subpiece_at = max(drain_at - 1, 0)

        if self.accum_pos < len(self.accum_buf):
            # RMW: element-wise add into the same position
            self.accum_buf[self.accum_pos].data = (
                self.accum_buf[self.accum_pos].data + t.data
            ) & 0xFFFF
        else:
            self.accum_buf.append(t)

        if t.st >= drain_at:
            last = self.accum_buf[-1]
            last.st = t.st - 1
            last.t_st = (t.t_st - 1) if (self.reduces_t_st and t.t_st > 0) else t.t_st
            # End token rides on the triggering tile: the reduced chunk's last
            # tile must carry it so the stream terminates downstream. (buffer.rs
            # handles end via a separate Message::End; on the BSV tile-tagged
            # path it must land on the final emitted tile.)
            last.et = t.et
            self.out.extend(self.accum_buf)   # finalize_chunk
            self.accum_buf = []
            self.accum_pos = 0
        elif t.st >= subpiece_at:
            self.accum_pos = 0
        else:
            self.accum_pos += 1

    # buffer.rs: fn force_drain_accum_on_close (triggered by Message::End)
    def force_drain_accum_on_close(self):
        if not self.accum_buf:
            return
        last = self.accum_buf[-1]
        last.st = max(self.ar - 1, 0)
        if self.reduces_t_st and last.t_st > 0:
            last.t_st = last.t_st - 1
        last.et = 1   # forced drain is the stream end
        self.out.extend(self.accum_buf)
        self.accum_buf = []
        self.accum_pos = 0


def load_trace(path):
    tiles = []
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            w = int(line, 16)
            scalar = (w >> 24) & 0xFFFF
            st = (w >> 16) & 0xFF
            et = (w >> 8) & 0xFF
            t_st = w & 0xFF
            tiles.append(TaggedTile(scalar, st, et, t_st))
    return tiles


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else "test/c10_trace.hex"
    ar = int(sys.argv[2]) if len(sys.argv) > 2 else 3
    reduces = (sys.argv[3].lower() in ("1", "true", "yes")) if len(sys.argv) > 3 else True
    out_path = sys.argv[4] if len(sys.argv) > 4 else None

    tiles = load_trace(path)
    orc = AccumOracle(ar, reduces)
    for t in tiles:
        orc.accum_ingest(t)
        if t.et == 1:
            # end token rides on this tile; the upstream then closes the stream
            orc.force_drain_accum_on_close()

    out = orc.out
    print(f"input tiles : {len(tiles)}")
    print(f"output tiles: {len(out)}   (accum_rank={ar}, reduces_t_st={reduces})")
    # st histogram of outputs
    from collections import Counter
    st_hist = Counter(t.st for t in out)
    print("output st histogram:", dict(sorted(st_hist.items())))
    et_positions = [i for i, t in enumerate(out) if t.et == 1]
    print("output et=1 at indices:", et_positions, "/ total", len(out))
    print("last 4 outputs (data,st,et,t_st):",
          [(hex(t.data), t.st, t.et, t.t_st) for t in out[-4:]])

    if out_path:
        # Machine-readable expected STRUCTURE for the BSV test: one line per
        # output tile, packed { st[7:0], et[7:0], t_st[7:0] } = 6 hex digits.
        # Data is intentionally omitted: the oracle sums with integer add while
        # BSV sums in bf16, so only the structural fields (counts/stop/end/t_st)
        # are convention-independent and safe to assert.
        with open(out_path, "w") as f:
            for t in out:
                f.write(f"{(t.st & 0xFF) << 16 | (t.et & 0xFF) << 8 | (t.t_st & 0xFF):06x}\n")
        print(f"wrote expected structure ({len(out)} tiles) to {out_path}")


if __name__ == "__main__":
    main()

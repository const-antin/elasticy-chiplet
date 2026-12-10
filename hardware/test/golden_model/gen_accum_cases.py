#!/usr/bin/env python3
"""Generate (input trace, oracle-expected structure) file pairs for the
parametric NON-PARALLEL accumulator unit test (mkAccumNonParReplay in
test/PMUAccumB2LTest.bsv).

For each case we build a fully-nested tensor of a given `shape` (outer->inner),
emit its tiles in row-major order with hierarchical stop tokens, then run the
buffer.rs oracle (accum_oracle.AccumOracle) at the given `accum_rank` to get the
EXACT expected output structure. The BSV PMU (rank=2, non-parallel accum) must
match the oracle's count + per-tile st + end token.

Stop token after a tile = number of trailing dims that just hit their max
(standard hierarchical stop-token encoding). The last tile additionally carries
et=1.  Input t_st is a fixed nonzero constant so the reduces_t_st path is
exercised (oracle and BSV both decrement it by one on the collapsed level).

Files written per case <name>:
  test/acc_<name>_in.hex   : input trace, 40-bit words {scalar[15:0] st[7:0] et[7:0] t_st[7:0]}
  test/acc_<name>_exp.hex  : expected structure, 24-bit words {st[7:0] et[7:0] t_st[7:0]}

We also print a BSV instantiation summary (input count, expected count) so the
harness module instances can hardcode the RegFileLoad hi indices.
"""
import sys, os, itertools, importlib.util

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("acc", os.path.join(HERE, "accum_oracle.py"))
acc = importlib.util.module_from_spec(spec); spec.loader.exec_module(acc)

IN_TST = 4   # fixed nonzero input t_st (matches the real c10_trace t_st)

def gen_nested(shape):
    """Row-major tiles of a fully-nested tensor `shape` (outer->inner)."""
    dims = len(shape)
    idxs = list(itertools.product(*[range(s) for s in shape]))
    N = len(idxs)
    tiles = []
    for n, ix in enumerate(idxs):
        st = 0
        for d in range(dims - 1, -1, -1):
            if ix[d] == shape[d] - 1: st += 1
            else: break
        et = 1 if n == N - 1 else 0
        tiles.append(acc.TaggedTile(n & 0xFFFF, st, et, IN_TST))
    return tiles

def write_in(path, tiles):
    with open(path, "w") as f:
        for t in tiles:
            w = ((t.data & 0xFFFF) << 24) | ((t.st & 0xFF) << 16) | ((t.et & 0xFF) << 8) | (t.t_st & 0xFF)
            f.write(f"{w:010x}\n")

def run_oracle(tiles, ar, reduces):
    # BSV and buffer.rs now share the accum_rank convention (drain at
    # st >= ar-1; see accum_oracle.py ACCUM_RANK CONVENTION), so the
    # config value is passed to the oracle unchanged.
    orc = acc.AccumOracle(ar, reduces)
    for t in tiles:
        orc.accum_ingest(t)
        if t.et == 1:
            orc.force_drain_accum_on_close()
    return orc.out

def write_exp(path, out):
    with open(path, "w") as f:
        for t in out:
            w = ((t.st & 0xFF) << 16) | ((t.et & 0xFF) << 8) | (t.t_st & 0xFF)
            f.write(f"{w:06x}\n")

# (name, shape, accum_rank, reduces_t_st)
# Distinct axis sizes so the output COUNT uniquely identifies which axis the
# accumulator collapsed (ar=N drains at st >= N-1, collapsing the
# level-(N-1) axis):
#   shape [3,4,5,2] (outer->inner), N=120:
#     ar=2 -> drain at st>=1 -> collapse size-2 axis -> 60
#     ar=3 -> drain at st>=2 -> collapse size-5 axis -> 24
#     ar=4 -> drain at st>=3 -> collapse size-4 axis -> 30
CASES = [
    ("d3452_ar2", [3, 4, 5, 2], 2, True),
    ("d3452_ar3", [3, 4, 5, 2], 3, True),
    ("d3452_ar4", [3, 4, 5, 2], 4, True),
    ("d3452_ar3_nored", [3, 4, 5, 2], 3, False),
]

def main():
    print(f"{'case':22} {'shape':14} {'ar':>3} {'red':>5} {'in':>5} {'exp':>5}")
    for name, shape, ar, reduces in CASES:
        tiles = gen_nested(shape)
        out = run_oracle([acc.TaggedTile(t.data, t.st, t.et, t.t_st) for t in tiles], ar, reduces)
        write_in(os.path.join(HERE, "..", f"acc_{name}_in.hex"), tiles)
        write_exp(os.path.join(HERE, "..", f"acc_{name}_exp.hex"), out)
        print(f"{name:22} {str(shape):14} {ar:>3} {str(reduces):>5} {len(tiles):>5} {len(out):>5}")

if __name__ == "__main__":
    main()

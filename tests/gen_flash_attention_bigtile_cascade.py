"""Emit FlashAttention cascade protobufs whose carried state is genuinely
larger than one hardware tile.

`test_flash_attention_full_cascade.py` builds the cascade with a 4x4 state
tile, which equals the hardware tile, so the downtiler folds it 1x1 and every
Scan gets a single control context -- a strictly serial loop carry. The
existing multi-context fixture reaches S=4 by downtiling that same graph at
`hardware_tile_size=2` instead, i.e. by shrinking the hardware rather than
growing the program. That proves the multi-context path but not that a real
program with a large logical tile compiles into it.

These graphs grow the LOGICAL tile instead and are downtiled at the real
hardware tile size of 4, so `num_contexts = (T/4)^2` comes from the program:

    T =  8  ->  2x2 =  4 contexts
    T = 16  ->  4x4 = 16 contexts
    T = 20  ->  5x5 = 25 contexts   (~the 23-cycle loop recurrence, so the
                                     first size that can hide it entirely)

The tile edge lengths here are relative to a hardware tile of 4, which is
what `elasticy`'s `TILE_SIZE_C` is set to. Real tiles are 16x16; 4x4 is a
build-time shrink to keep BSV elaboration tractable, and since these runs do
no arithmetic (the ALU is a stub) the absolute size is immaterial. What
determines behaviour is only the FOLD, logical/hardware, so T=20 over a
4x4 tile is the same 5x5 = 25 contexts a real 80x80 state would fold into on
16x16 hardware -- same sub-tile counts, same interleaving. Read the sizes
below as ratios, not as real tensor shapes. Downtiling must nonetheless use
the value the BSV was built with (4), or the generated configs assume a fold
the fabric's `Tile` type does not match.

Note the cascade contains `pv = exp_term @ v`, a real tile matmul, so a TxT
state also multiplies the matmul out to (T/4)^3 hardware tile-matmuls per
step. That work is feed-forward -- it enters Scan C as an addend, not as part
of the loop carry -- so it does not lengthen the recurrence, but it does
consume MMUs and can become the next bottleneck.

Run (needs the `step_tl` conda env, which has torch/sympy):
    PYTHONPATH=src:src/proto python3 tests/gen_flash_attention_bigtile_cascade.py
"""

import argparse
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, ".."))

from tests.test_flash_attention_full_cascade import build_graph  # noqa: E402

from sim.hwsim_ser import serialize  # noqa: E402

HARDWARE_TILE = 4


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out-dir", default=os.path.normpath(
        os.path.join(HERE, "..", "..", "hwsim", "examples")),
        help="where to write the protobufs; point this at a worktree's "
             "examples/ if you are not working in the submodule itself")
    ap.add_argument("--tc", type=int, default=1024,
                    help="scanned-axis length (steps per invocation)")
    ap.add_argument("--tiles", type=int, nargs="+", default=[8, 16, 20],
                    help="logical state tile edge lengths, each a multiple of 4")
    args = ap.parse_args()

    for t in args.tiles:
        if t % HARDWARE_TILE:
            raise SystemExit(f"tile edge {t} must be a multiple of {HARDWARE_TILE}")
        fold = t // HARDWARE_TILE
        # `weight_transposed=True` is required, not cosmetic: `pv`'s matmul has
        # to be tiled now that the state exceeds one hardware tile, and the
        # downtiler only implements tiling for `MatmulT`.
        graph = build_graph(tc=args.tc, tile_row=t, tile_col=t,
                            weight_transposed=True)
        name = f"flash_attention_cascade_tc{args.tc}_state{t}x{t}.pb"
        out_path = os.path.join(args.out_dir, name)
        serialize(graph, out_path, functional=False, hwsim_config=None)
        print(f"wrote {out_path}  (state {t}x{t} -> {fold}x{fold} = "
              f"{fold * fold} contexts at hardware tile {HARDWARE_TILE})")


if __name__ == "__main__":
    main()

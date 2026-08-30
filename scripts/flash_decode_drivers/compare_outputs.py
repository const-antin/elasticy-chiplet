#!/usr/bin/env python3
"""Compare functional-sim output tensors across flash-decoding chunk counts.

Flash decoding is PARTITION-INVARIANT: softmax over a set does not depend on how
the KV axis is split, and the merge epilogue sums over chunks. So FA at any C
must agree with FA at C=1 to floating-point reassociation error.

WHAT THIS PROVES: that the chunked path computes correct flash decoding.
WHAT IT CANNOT PROVE: that step_perf's dealing convention matches the fabric's.
Strided dealing (chunk c owns j = c mod C) and sequential dealing are both valid
partitions and give the SAME numbers, so no value comparison can tell them apart.
That is a modelling-fidelity question, checked structurally against the documented
Scan.chunk_factor contract in ops.proto, not numerically.

Usage: compare_outputs.py ref.npy cand.npy [label]
"""
import sys
import numpy as np

ref_p, cand_p = sys.argv[1], sys.argv[2]
label = sys.argv[3] if len(sys.argv) > 3 else f"{cand_p} vs {ref_p}"

a, b = np.load(ref_p), np.load(cand_p)
print(f"=== {label} ===")
for nm, x in (("ref ", a), ("cand", b)):
    print(f"  {nm} shape {x.shape} {x.dtype} finite={np.isfinite(x).all()} "
          f"|x| mean {abs(x).mean():.6e} max {abs(x).max():.6e} nonzero {(x != 0).sum()}")

if a.shape != b.shape:
    print(f"  SHAPE MISMATCH -> FAIL")
    sys.exit(1)

# An all-zero or constant candidate would "match" a tolerance test vacuously if
# the reference were also degenerate; assert the reference is real signal first.
if not np.isfinite(a).all() or abs(a).max() == 0:
    print("  REFERENCE IS DEGENERATE (all-zero or non-finite) -> test is VACUOUS")
    sys.exit(1)

d = np.abs(a - b)
denom = np.maximum(np.abs(a), 1e-30)
rel = (d / denom).max()
print(f"  max abs diff {d.max():.6e}   max rel diff {rel:.6e}")
print(f"  bit-identical: {np.array_equal(a, b)}")
ok = np.allclose(a, b, rtol=1e-4, atol=1e-6)
print(f"  ALLCLOSE(rtol=1e-4, atol=1e-6): {ok}")
print("  VERDICT:", "PASS" if ok else "FAIL")
sys.exit(0 if ok else 1)

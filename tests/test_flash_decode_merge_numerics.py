"""Numeric validation of the SHIFT-FREE flash-decode merge, in torch.

WHAT THIS DOES AND DOES NOT COVER
---------------------------------
Covers: the merge ALGEBRA actually shipped in flashattn.py -- that taking m* = 0
instead of m* = max_c m_c is numerically equivalent, and at what logit magnitude
the reduced exponent range of m* = 0 breaks down.

Does NOT cover: the lowered STeP/hwsim graph, or the fabric. Bluesim cannot check
numerics at all (`mkALU`'s compute_binary returns x + y regardless of opcode), and
both step_perf functional paths are currently broken for this program:
  - full decode layer: PanicException, assertion left == right,
    left [0, 128] right [16, 128]  (naive AND FA, so pre-existing)
  - L4 region pb: run_graph panics on a missing file even with
    functional_sim=False
So this is the strongest numeric statement available without fixing that
plumbing. See NEXT_STEPS.md item 2.

Run: PYTHONPATH=src python3 tests/test_flash_decode_merge_numerics.py
"""
import torch

torch.manual_seed(0)


def reference_attention(q, K, V):
    """Plain softmax attention, fp64, the ground truth."""
    s = (q.double() @ K.double().T)
    w = torch.softmax(s, dim=-1)
    return w @ V.double()


def chunked_merge(q, K, V, C, shift):
    """Flash decoding: C independent online-softmax chunks, then the merge.

    `shift` selects m*:  "max" = textbook max_c m_c,  "zero" = the shipped m* = 0.
    Mirrors flashattn.py: per-chunk (m_c, l_c, O_c) then
        out = sum_c w_c O_c / sum_c w_c l_c,  w_c = exp(m_c - m*)
    """
    n = K.shape[0]
    assert n % C == 0, "keep the tail exact"
    step = n // C
    ms, ls, Os = [], [], []
    for c in range(C):
        Kc, Vc = K[c * step:(c + 1) * step], V[c * step:(c + 1) * step]
        s = q.double() @ Kc.double().T
        m = s.max()
        p = torch.exp(s - m)
        ms.append(m); ls.append(p.sum()); Os.append(p @ Vc.double())
    ms = torch.stack(ms)
    mstar = ms.max() if shift == "max" else torch.zeros((), dtype=torch.float64)
    w = torch.exp(ms - mstar)
    num = sum(w[c] * Os[c] for c in range(C))
    den = sum(w[c] * ls[c] for c in range(C))
    return num / den


def run(scale, n=256, d=64, Cs=(1, 2, 4, 8)):
    """`scale` multiplies the logits, probing the exponent-range limit."""
    q = torch.randn(d) * scale
    K = torch.randn(n, d)
    V = torch.randn(n, d)
    ref = reference_attention(q, K, V)
    logit_max = float((q.double() @ K.double().T).max())
    out = [f"  logit_max={logit_max:+8.1f}"]
    for C in Cs:
        e = {}
        for shift in ("max", "zero"):
            got = chunked_merge(q, K, V, C, shift)
            err = float((got - ref).abs().max())
            rel = err / float(ref.abs().max())
            e[shift] = (err, rel, bool(torch.isfinite(got).all()))
        out.append(
            f"C={C}: max-shift rel={e['max'][1]:.2e}  "
            f"shift-free rel={e['zero'][1]:.2e}"
            + ("" if e["zero"][2] else "  *** SHIFT-FREE OVERFLOWED ***")
        )
    print("   ".join(out))
    return logit_max


if __name__ == "__main__":
    print("=== merge algebra: shift-free vs max-shift vs fp64 reference ===")
    for scale in (0.1, 1.0, 2.0, 4.0, 8.0):
        run(scale)
    print()
    print("=== where does the shift-free merge break in FLOAT32? ===")
    for scale in (1.0, 4.0, 8.0, 12.0, 16.0, 24.0):
        q = (torch.randn(64) * scale)
        K, V = torch.randn(256, 64), torch.randn(256, 64)
        lm = float((q.double() @ K.double().T).max())
        # replicate the shipped path in fp32, which is what the fabric would use
        s = (q @ K.T)
        step = 256 // 4
        ms, ls, Os = [], [], []
        for c in range(4):
            sc = s[c * step:(c + 1) * step]
            m = sc.max(); p = torch.exp(sc - m)
            ms.append(m); ls.append(p.sum()); Os.append(p @ V[c * step:(c + 1) * step])
        w = torch.exp(torch.stack(ms))          # m* = 0
        num = sum(w[c] * Os[c] for c in range(4))
        den = sum(w[c] * ls[c] for c in range(4))
        ok = bool(torch.isfinite(num / den).all())
        print(f"  logit_max={lm:+7.1f}  exp(m_c) max={float(w.max()):.3e}  "
              f"{'finite' if ok else '*** OVERFLOW (inf/nan) ***'}")

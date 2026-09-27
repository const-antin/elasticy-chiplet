# Bank split experiments: rejected for cycle equivalence

Baseline nested split: 515 generated rules, 5.684s, 7.873GB allocated.
Bank DWire write channels: 7 rules, 0.368s, 0.829GB allocated.
Factored selection before split: 7 rules, 0.466s, 0.777GB allocated.

These amplified microbenchmarks demonstrate exponential rule expansion, but neither candidate preserves arbitration. Randomized competing writers with depth-two completion FIFOs and backpressure diverged in completion counts: DWire at cycle895 (candidate one completion behind), factored at cycle24 (candidate one ahead). Memory checked one rotating address each cycle; count divergence fails before broad correctness can be claimed. Test scripts must inspect FAIL text: Bluesim finish(1) returned host process zero.

The proposed 14-line phase7_store factoring patch is retained as rejected-phase7-factor.patch for research only, NOT applied. No bank changes are in experimental hardware source. Routing packed+noinline is the independently validated next full-core candidate.

## First mismatch input reconstruction

The deterministic LFSR drive shows the count difference observed at cycle24 follows cycle23 control0xcef7: both producers enabled, writer0 targets body, writer1 head, both completion queues drained. Factoring permits one additional operation. The DWire difference observed at cycle895 follows cycle894 control0x2817: both enabled, writer0 head, writer1 body, neither queue drains; candidate loses one completion. These establish changed bank concurrency, not payload corruption (the tests terminate at first timing mismatch).

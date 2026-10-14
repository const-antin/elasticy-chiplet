# Live delivered-bandwidth check

These are partial-run observations from the corrected 8x8 sweep, not completed full-layer results. Target identities join unambiguously to native-link-audit.json (1225 neighbor edges, zero ambiguous keys). Traces timestamp delivery to destination units, not crossing the chiplet boundary. Local routing/buffering can shift arrivals between windows, including slight apparent overshoots.

At configured 16/125 tiles/cycle, multiple single-stream neighbor connections deliver 128 payload tiles in a 1000-cycle execution window. One example is chiplet (3,2) to (3,3), execution cycles 2000..3000. Some other delivery windows reach 129..134; these are not evidence of boundary-rate violations because boundary timestamps and instantaneous queued demand are not logged.

For the same stream 1554->1562, chiplet (3,1) to (3,2), the 0.5 run delivers 180 tiles with all 179 interarrival gaps exactly 2 cycles (first 1008, last 1366). The 0.128 run delivers its 180 tiles between 1550 and 3056, with short bursts separated by refill waits (first-to-last inclusive rate 0.11944). The 16/125 budget is a burst-capable shared token bucket, not uniformly spaced 0.128 pacing.

The destination traces support removal of the old single-channel 0.008 cap. Exact per-boundary fairness and capacity are verified separately by the saved cycle-by-cycle production BSV/Rust allocator test; the live workload logs do not expose per-channel pending demand.

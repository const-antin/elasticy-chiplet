Completed placement ablations, 2026-11-04
BS16, ISL131072 full/global attention, 64 chiplets, grid_n=4.
Frozen graph, packing and hardware; regular PMU, depth20 links and local bound
20 connections per physical link; neighbor-only routes. No hardware rebuild.

                         cycles   full-run read-credit utilization   KV-window skew
Original                 397862   59.641628%                         85.082838%
Feedback-only            400613   59.232071%                         88.578328%
Congestion-aware         334431   70.953762%                         51.246614%

All have 15186648 external read credits including 8388608 KV reads;
131072 accepted KV reads per engine. Credits include metadata/padding,
not byte-accurate BF16 HBM utilization. Payload is synthetic timing/control.
No numerical correctness claim follows from these runs.
Skew = 100*(maximum window - minimum window)/median window, where each
window runs from first to last accepted KV read inclusive. Input and End
observations do not establish compute retirement.

Both measured 5% gates FAIL. Congestion-aware improves full-layer cycles
15.94%, but does not achieve the requested few-percent skew. Feedback-only
is 0.69% slower than original; recurrence distance alone is insufficient.
Congestion-aware median KV window is 135667.5 cycles, near the 131072-read
floor, but ranks 8,41,49,54,57 exceed 180000 cycles. Maximum is 201723.
This concentrates the remaining investigation on five stragglers, without
slowing the fast engines to manufacture low skew.

Static service estimates omitted fixed/carry and cross-chiplet traffic and
cannot certify runtime skew. Next needed: correlate these five engines'
actual routes and accepted-read stalls with fixed streams, link arbitration,
backpressure, PMU service and phase transitions; include all competing traffic
in placement scoring, then validate a new candidate in hardware. These are
hypotheses to measure, not established causes of each remaining stall.

Rebuild plots with Python + matplotlib:
  python investigations/attention-skew-20261102/plot_completed_comparison.py
The sibling saved result directories retain status, full-run utilization,
per-chiplet phase input timings, accepted reads and explicit measured gates.

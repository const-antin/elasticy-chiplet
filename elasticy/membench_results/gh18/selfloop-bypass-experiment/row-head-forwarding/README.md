# Row-head forwarding regression

Failed N32 experiment first diverges at output16: control value256/st0/t_st1,
experiment value536/st0/t_st0. The final row-head write and first store-token
acceptance can now occur in the same cycle; the old head table supplies stale
state to the read snapshot.

Existing external-loop Shape8x2 test PASS (session52411) does not exercise this.
Private adapted test uses internal repeat1 with no promotion, production pipeline
FIFOs, exact payload and stop checks, trailing End, and rejects leaked tokens.
Before forwarding: session24062 exit1, two payload mismatches, zero stop mismatches.
After forwarding: session44761 exit0, zero payload/stop mismatches, PASSED.
The change forwards the single current row-head write into both token acceptance
snapshot paths, retaining the stored table for all other entries.

This supports the timing diagnosis on the focused case; N32 fabric correctness
and performance remain unproven. Production sources remain unchanged.

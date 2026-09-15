# Attempt 8: independent external-token presentation

All three focused retirement tests PASS: ordinary128, backpressure128,
repeat4+backpressure512, zero mismatches and End. Session49248 exit0.
The compiler schedule no longer serializes token presentation against output
forwarding. A small N32 B2L benchmark is being built; performance is unproven.
Production sources are unchanged. DEBUG_PMU_L1 is enabled in this experiment.

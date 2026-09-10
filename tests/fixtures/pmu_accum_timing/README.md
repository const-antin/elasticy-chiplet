# Accumulating PMU timing probe

`input.hex` records the stop ranks of the first 64 complete accumulation groups
received by PMU(9,3), input 1, in the successful 3×3 regular
`dynamic_combined_elasticy` run (`run-tc77n8o0`). It contains 2,016 data beats;
this test generates a trailing End after them and uses a constant tile payload.

The input consists of two-tile subpieces, with stops `[0, 2]`. Each group ends
with a stop >=3. With `accum_rank=4`, the nonparallel PMU reduces the subpieces
into two output tiles and decrements the final stop by one. `expected.hex`
therefore has `[0, terminating_input_stop - 1]` per group, 128 beats total.
`counts.hex` contains the input and expected output lengths as two u32 words.

Three identical PMUs use different token feedback, producer and consumer timing.
The first is unjittered; the others use deterministic LFSRs. This is intended to
isolate the PMU path from the fabric's following Accum(rank=1) operator. It does
not establish completion of the full 2×2 workload.

Run `python tests/run_pmu_accum_timing_probe.py` from the parent repository.

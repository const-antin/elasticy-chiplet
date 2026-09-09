# Representative per-head decode experiment

Workload: batch 16, 2,048 cached tokens per request, head dimension 128,
one attention head. Sequence/K/V parallel degrees are all two. This is
attention plus KV update, not projections or a full decoder layer. As in the
existing helper, softmax uses unscaled QK scores.

Program: `example/programs/decode_chiplet_b16_s2048_d128.py`.
The shared builder in `tiny_decode_chiplet.py` now accepts dimensions; its
original default smoke workload is unchanged.

## Verified before Bluesim

- The two-request regression and full-size numerical/cache-update regression,
  together with the original smoke regression, pass (3 tests). These check
  attention against an independent PyTorch expression and all four cache
  writeback arrays, including request separation.
- Full-size step-perf reports 84,194 cycles. The separate PyTorch comparison
  has maximum absolute error 4.190951585769653e-09.
- DFSIM ends at tick 16,085, with zero error records. Each of eight KV read
  outputs has 4,096 tiles and End. Final output has 128 tiles and End. Each
  of four KV write data inputs has 64 tiles and End.
- Placement fits the existing 2x2 chiplet, local GRID_N=3 fabric.

Results directory: `example/out/decode_chiplet_b16_s2048_d128/`.
`numerical-tests.log` records the tests; `hwsim/dfsim_trace.jsonl` records the
DFSIM baseline. `pnr-console.log` and `encoder.log` record placement and fresh
instruction encoding. The flow's `run_flow.log` is overwritten by later stages.

## Temporary generated-model changes

The existing Partition End-handshake workaround is retained. SelectGen is
copied to `elasticy/build/bluesim/chiplet_decode_batched_hack/mkSelectGen.cxx`
and extended from singleton-only rank emission to suffix-boundary stop tokens.
It handles the static [16] and [16,1] metadata shapes and retains the hardware
64-entry table limit. The temporary patch and generated executable are deliberately
excluded from this PR. See `chiplet-decode-early-exit-diagnosis.md` for the
underlying defects and the source-level contracts that need repair.

Only this module is recompiled, then linked with the existing N3 fabric objects
and patched Partition. No production BSV or full fabric rebuild is involved.
Executable: `elasticy/build/bin/chiplet_decode_n3/mkChipletSystemTest_batched_hack`.

In the isolated `bluesim_run/`, all eleven metadata files are padded to 32 hex
digits per word, without changing values. Fresh instructions are copied from
the encoder and byte-checked by the sweep harness. The existing file-ID alias
means output 147 is written to 19.hex; this run has no reader using ID 19.

## Bluesim status

The unthrottled baseline completed in **12,404 execution cycles**, taking
849.37 seconds wall time. The harness verified a clean exit, explicit completion
markers, 128 output tiles in 19.hex and 64 in each of 72.hex, 90.hex, 108.hex,
and 126.hex. The CSV, manifest and output fingerprints are preserved under
`bluesim_baseline/`. Large raw logs remain local.

This measurement required the excluded generated-code workaround. A clean
checkout does not yet reproduce the successful Bluesim run: the production
SelectGen and Partition defects still need proper source-level fixes.
There is no decode bandwidth sweep or claim of numerical equivalence from
Bluesim. The complete mapped-channel comparison has not been finalized;
127 observed channel prefixes matched DFSIM during the running check.

Bluesim's synthetic/reduced-width datapath does not validate floating-point
attention numerics; those are checked in step-perf above. DFSIM and Bluesim
also have different timing models, so compare workload counts and stop tokens
as well as reporting their respective cycles.

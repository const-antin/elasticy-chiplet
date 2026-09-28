# Opt-in exact-volume monolithic placement

Set `HWSIM_PLACER_TRACE_VOLUMES` to JSON exported by `export_trace_volumes.py GRAPH TRACE_DIRECTORY --output FILE`. The graph SHA256 and each traced channel producer ID are checked; these checks are not a complete compiler/lowering fingerprint. Missing physical-channel counts fail explicitly. Closed ordinary rank15 boundary outputs inherit their input counts. Defaults are unchanged.

The annealing objective replaces logical channel counts with completed-trace Tile counts (zero-data control edges retain weight1). These are whole-trace service loads, not simultaneous rates or measured VC utilization. DOT links remain logical channel counts and their labels explicitly say so.

Focused tests verify the measured Mamba swap counterexample (logical-count objective prefers original, trace-weighted objective prefers the improved swap), exact boundary inheritance, missing-channel rejection and stale producer rejection. CLI rejects an incorrect graph hash before lowering. The exact selected Mamba graph passed full placement and code generation with unchanged packed groups.

## Current phase-scope limitation

`phased_pnr.rs` places only native/early groups in each phase. Reserved carried groups occupy unavailable sites and connections to them are omitted from its phase problem. This existing behavior also limits the new objective: recurrence reports maximum included load1552, whereas auditing every emitted physical channel gives1632, including g43 and boundaryg314 traffic. The emitted configuration audit is authoritative for whole-phase loads. Fixed carried endpoints must be added to the objective in a subsequent change without making those placements movable.

Full emitted phase maxima change from [1248,192,132,480,3088,768] to [1200,145,120,336,1632,768]. Hardware replay PASSED13223 execution cycles /13549 global done, versus14061 original and13348 first manual swap. Read/write grants15531/460 versus15540/459 baseline are not identical. The measured speedup is5.96% on the same hardware and original read2/write1 limits. See `mamba-volume-result.json` for graph/config/instruction hashes. Configuration and original hardware/memory limits remain isolated from the baseline.

## Selected Mamba placement invocation

From the repository root, after generating the selected numerical graph and completed strict trace:

```sh
python3.11 investigations/new-models/performance/packing/export_trace_volumes.py \
  artifacts/parallelize-flattening/reconvergence-fifo/numerical/mamba_layer.pb \
  artifacts/parallelize-flattening/reconvergence-fifo/strict-volume-audit \
  --output /tmp/mamba-exact-volumes.json
HWSIM_PLACER_TRACE_VOLUMES=/tmp/mamba-exact-volumes.json \
HWSIM_DESIGN=designs/monolithic-n4-4x4.json \
HWSIM_PACK_SEED=2 HWSIM_PACK_ITERS=200000 \
HWSIM_PLACER_SEED=42 HWSIM_ANNEAL_ITERS=10000 \
HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1 HWSIM_BOUNDARY_MMU_CONTEXT=5 \
hwsim/target/release/pnr \
  --pb artifacts/parallelize-flattening/reconvergence-fifo/numerical/mamba_layer.pb \
  --out-dir /tmp/mamba-volume-placement
```

This isolates the volume-only candidate: leave `HWSIM_SEPARATE_META_CONTEXT` and `HWSIM_PLACER_CARRY_TRAFFIC` unset. The graph hash is recorded in the result JSON. Later candidates use separate output directories and explicit extra flags.

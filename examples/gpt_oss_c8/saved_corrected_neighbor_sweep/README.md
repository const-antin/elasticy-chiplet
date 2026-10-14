# Corrected neighbor decode sweep — running

This directory is reserved for the corrected 13-point sweep. It must not be
mixed with the historical measurements in ../saved_neighbor_sweep.
The compiler fix and 22 passing lowering tests are recorded in
../saved_mask_streaming_correction. Nineteen collector/address audit tests passed. The full GPT-OSS FlashDecode
numerical/structural suite passed all 97 tests in 641.17 seconds; its log is
saved as gpt-oss-numerical-tests.log. These tests execute the STeP/eager
reference path, not real-valued BSV arithmetic or the corrected native lowering.

The fixed lowering streams single-physical-row broadcast masks directly instead
of materializing a sequence-sized PMU buffer. Hardware acceptance still requires
full-layer completion, exact-once KV address coverage, and zero temporary spill
and reload. No corrected point has passed those gates at this checkpoint.

## Configuration

BS=1, context 131072, local C=8, regular PMU, grid_n=4, neighbor-only collectives.
The grid sizes are 2×2, 4×4, and 8×8. HP/SP is 4/1, 8/2, and 8/8;
expert TP equals chiplet count, EP=1. Each grid runs directional link budgets
1, 1/2, 1/4, and 16/125 tiles/cycle with DAM visibility latency 1. The additional
8×8 bandwidth-1 point uses latency 2. Local memory read-credit refill is
one tile per chiplet per cycle. Preserve 20 local connections per physical link.
This is distinct from payload FIFO depth. The selected router has five data VCs,
two tiles per VC and control depth two. DAM boundary data/control depth is one;
feedback depth equals latency. Latency 2 can therefore affect throughput too.

At 16/125 the current allocator gives at most one held credit to each active
port per refill, and discards unused refill credits. The nominal aggregate
ceiling requires at least 16 active requesting ports. See the original snapshot's
bandwidth-port-saturation.json for measured allocator behavior.

## Locations and execution

Corrected sources: example/out/neighbor_sweep_128k_g{2,4,8}_streaming_masks.
Corrected result root: example/out/neighbor_sweep_128k_streaming_masks.
Lagos checkout: /home/hossfeld/codex-runs/chiplet-neighbor-sweep-20261013.
lagos_queue.py records the launch configuration: four 2×2 jobs, two 4×4 jobs,
and one 8×8 job can execute concurrently. Existing native regular-PMU models
are explicitly selected and validated by the backend; no PMU or connection
capacity is increased. The hardware payloads are synthetic. Numerical reference
tests are separate and do not establish numerical accuracy of this hardware run.

The archive is written after all three corrected placements are encoded.
It includes encoded instructions, placements, control reader images and their
small numerical sidecars, main/STeP/compiler/RTL commits and patches, and
reproduction scripts. It excludes large numerical weight arrays and hardware
SDK/toolchain binaries. Do not claim the archive exists until its manifest and
checksum verification have completed.

To run a frozen point in a configured checkout after extracting the archive:

```sh
python scripts/run_neighbor_decode_sweep.py --point g4_bw1-1_lat1   --source /path/to/extracted/workloads/g4 --results example/out/fresh_corrected_sweep
python scripts/collect_neighbor_decode_sweep.py   --root example/out/fresh_corrected_sweep --output example/out/fresh_corrected_sweep/summary   --require-complete
```

Run all 13 unique points before requiring completion. Use a fresh result root;
the runner refuses duplicate output directories. No old timing is substituted.
The selected-model provenance remains in ../saved_neighbor_sweep/selected-model-provenance.tar.gz;
these models are unchanged by the compiler fix. Nothing has been pushed.

## Archive and launch checkpoint

All three corrected workloads are encoded and archived. The freezer verified
620 archived inputs against SHA-256 and size. snapshot-verification.json records
the archive digest. All 13 measurements are commissioned on Lagos: seven live
hardware drivers and six queued points were verified at this checkpoint. No
corrected hardware result has yet passed its completion and traffic audits.

## Local capacity handoff

The still-queued 8×8 latency-2 and 16/125 points were reserved on Lagos before
launching them locally, using the same corrected encoded workload. local_queue.py
and execution-assignments.json record this change. The remote runner skips these
reserved points; the other 11 remain on Lagos. Collect the local result root and
its lagos-results mirror together, so each accepted point appears exactly once.

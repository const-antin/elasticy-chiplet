# Mamba and DFlash recovery

## Current verification scope

Both corrected model graphs pass native numerical validation and strict lowered
DFSIM validation. Both hardware runs now report global completion. Mamba’s earlier stall at cycle 7,070 was fixed by a reconvergent-branch FIFO and placement of one boundary buffer in a spare MMU. Hardware runs use the
existing scalar-width-1, 16-by-16-tile design with neighbor support; mock tensor
payloads in those runs validate control/termination, while native runs independently
validate numerical outputs. A hardware completion result is not a floating-point
hardware accuracy claim.

| Model | Native simulator cycles | Strict DFSIM cycles | Numerical checks | Hardware |
| --- | ---: | ---: | --- | --- |
| Mamba | 7,019 | 5,050 | Main outputs; random D and full state traces pass | Complete: 14,061 execution cycles |
| DFlash | 185,658 | 161,152 | All eight checkpoints pass | Complete: 390,310 execution cycles |

These cycle counts belong to different simulators and must not be treated as
measured hardware speedups.

## Adopted changes

- `aec97f3a`: standalone and PMU DFSIM accumulations flush pending arithmetic
  on End, including the fused PMU input path.
- `bd89a114`: closed, unobserved identity reference loops use internal
  repeat=1 without promotion; data-only passthrough loops have no physical
  reference target. Rustsim honors the promotion flag.
- `dfa54a2b`: flattened Parallelize lanes connect directly, without generated
  per-lane PromoteOuter; explicit model operand framing repairs Mamba.
- `bbc3dd48`: explicit DFlash operand framing matches flattened lanes.
- `f2e5fb7a`: phase crossings require proven whole-stream absorption, recovering
  historical fixes `30614233` and `3eb7c664` from qwen16-flatten-fix.

Ordinary PMU reuse is deliberately conservative: executable reader framing can
certify a single full-stream chunk, but stale shape metadata and arbitrary
multi-chunk windows cannot certify absorption. Tested multi-chunk cases are
evidence for those configurations, not a general queue-capacity theorem.

## DFlash failure evidence

The first replay removed phantom reference targets from passthrough buffers and
advanced beyond the previous stall. The next stall was downstream backpressure,
not a lost reference End or close reply: the MMU self-reference connection was
closed. A data connection admitted 257 flits, received 245, and retained 24
unconsumed flits.

The blocked path formed a resource wait from MMU(7,5) SID0 through intermediate
groups back to SID1 on the same MMU. A normal five-chunk PMU window was incorrectly
classified as a whole-stream phase boundary for an eight-chunk input. A focused
hardware reproducer blocks with five chunks and completes with eight, with output
held until input End. No transport-protocol workaround was applied.

## Evidence

- `artifacts/parallelize-flattening/closure-normalized/`: Mamba graphs, numerical
  checks, strict DFSIM and placement provenance.
- `artifacts/parallelize-flattening/dflash-closure-normalized2/`: DFlash graph,
  numerical checks, strict DFSIM and corrected-boundary placement.
- `artifacts/hardware-debug/dfsim-accumulator-end/`: End-flush regressions.
- `artifacts/hardware-debug/pmu-identity-feedback/`: identity-loop hardware A/B.
- `artifacts/hardware-debug/pmu-whole-stream-absorption/`: blocked-output probes.
- `investigations/compile-time-experiments/hardware-profiling/model-stall-diagnostics/`:
  DFlash live-state postmortem and phase-boundary proof.

## Runtime boundary-volume audit

DFlash strict tracing counted all 17 selected boundary inputs directly. Each
has exactly one End, carries 152–320 tiles except a 256-tile case, and has stop
levels below 15. The largest single-chunk hold needs 40 of 128 eight-tile sets.
This independently checks this model despite stale metadata underestimates
(40 versus 320 tiles and 8 versus 256 tiles). Evidence is in
`artifacts/hardware-debug/dflash-boundary-count-audit/`.

Mamba’s earlier direct-boundary placement used 17 audited holds: four of 48
tiles, eleven of 96 tiles, and two of one tile. Every stream has one End and
stop levels below 15; the largest hold uses 12 of 128 sets. All six stages
fit in that earlier placement (PMU native plus reserved: 29, 24, 32, 23, 36, 19). The cache source
audit confirms both models use hardware containing the #80 tail and neighbor
fixes. See `phase-boundary-volume-audit.md` and its compact JSON evidence.

## Build-time result

The earlier isolated full-node benchmark measured 4,185.94 seconds baseline and
996.23 seconds optimized (4.20x wall-time improvement), including BSV, generated
C++ and linking. This is one representative node class, not a measured six-class
full-system speedup. See the separate `WHOLE-NODE-RESULTS.md` report for correctness
gates and memory-measurement limitations. No further optimization exploration is
part of this recovery work.

## Final Mamba recovery

The selected FIFO graph retains six phases and four state shards. Recurrence fits
36/36 standalone PMUs and 7/16 MMUs using `HWSIM_BOUNDARY_MMU_CONTEXT=5`;
no extra execution stage was introduced. See [the final hardware report](mamba-reconvergence-hardware.md)
for exact graph/configuration hashes and completion evidence.

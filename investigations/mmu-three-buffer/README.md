# Spatial GEMM with three buffers in each MMU group

This experiment changes both compiler packing and Bluespec hardware. It uses
`Linear_Spatial(..., grid_rows=4, grid_cols=4, share_weight_readers=True,
spatial_activation_reads=True)` for X[1024,1024] × W[1024,1024]ᵀ.
The fabric is `designs/monolithic-n4-4x4.json`: one 9×10 physical tile map split
into 4×4 DAM contexts, each containing one GRID_N=1 compute motif. There are
16 MMUs. The partition seams represent on-chip wires, not throttled chiplet links.

## Mapping

Rows partition K; columns partition N. Four activation readers load disjoint
K shards and broadcasts forward those tiles across each spatial row. Four
shared weight readers, one per N column, interleave their four K shards.
Each cell computes X[:,Kr] × W[Nc,Kr]ᵀ. Vertical additions combine K partials;
column reassembly returns the complete output. This reuses the existing STeP
kernel; `example/programs/mmu_three_buffer_spatial.py` selects its parameters.

Each MMU physically instantiates:

```
input Bufferize → weight Bufferize → MMU → Accum → output Bufferize
      pmu1              pmu2         mmu1    cu1          pmu3
```

The first two stages operate on different operand lanes. Their unused lanes
pass through the stage pipeline. The MMU's result feeds its scalar accumulator,
then the output PMU. Each PMU has its own unchanged 128-set × 8-frame memory:
1024 physical tiles, nominally 512 KiB in BF16-equivalent payload capacity.
The 48 embedded memories therefore add 24 MiB nominal BF16-equivalent storage.
These embedded buffers are local: a spill or remote-memory request fails
explicitly instead of gaining unmodeled memory bandwidth. Ordinary group
interconnect traffic, including output-buffer token feedback, remains supported.

The compiler folds static operand token replays into their PMUs, then seeds
packing from GEMMs. A complete legal five-operator core is kept together while
the remaining graph is packed. Existing phase, ownership, convexity, and port
checks still apply. No additional metadata/CU slots were necessary for the four
selected tilings. Broadcasts, reformatting and inter-cell sums use other groups.

`verify_groups.py` checks all 16 generated group configurations, three active
non-passthrough buffers per group, the accumulator, distinct operand lanes,
MMU→Accum→output-buffer connectivity, and 16 distinct physical placements.
It rejects a missing output buffer or a broken accumulator-to-buffer lane.

## Experiment controls

The four logical (M,K,N) tiles are (32,32,32), (32,64,64), (64,64,64),
and (64,64,128). Hardware tiles remain 16×16. Matrices, seed42, spatial grid,
fabric, scalar width, and simulation settings remain fixed. Only the new group
is benchmarked; there is no old-group baseline.

DAM uses its one-bit scalar timing configuration. Tensor payload reads and
writes are mocked through the existing `DAM_MOCK_TENSOR_READS/WRITES` options:
address generation, request/credit control, stop tokens, operators and routing
still execute. This avoids measuring the simulator's character-by-character
hex-file seek engine. The Bluespec numerical arithmetic is already stubbed;
these are timing/control runs, not floating-point GEMM accuracy claims.
Numerical validation is performed separately in STeP against PyTorch.

Each accepted run must complete the hardware, emit exactly 4096 writer tile
events and one writer End, and have matching execution-cycle/completion records.
Use `CHIPLET_EXECUTION_CYCLES` (start-to-global-done), not host time or max trace
CC. Scripts retain failed runs as failures and do not infer their timings.

## Roofline definitions

Useful GEMM work is 2×1024³ = 2,147,483,648 FLOPs. Each simulated MMU can accept
one physical 16×16 tile multiplication per cycle, so the 16-MMU useful compute
ceiling is 131,072 FLOPs/cycle and the ideal compute time is 16,384 cycles.
Unrelated CU/PMU ALU capacity is excluded from this GEMM ceiling.

Memory bytes use BF16-equivalent payloads (512 B per physical tile), not the
one-bit simulation encoding. They include repeated off-chip reads implied by
the compiled reader shapes; shared readers do not imply persistent whole-weight
residency. For logical tiles (Lm,Lk,Ln):

- Activation reads: 2MK × N/(4Ln) bytes.
- Weight reads: 2KN × M/Lm bytes.
- Final output writes: 2MN bytes.

Compiled reader shape products independently check these formulas. Separate
read/write limits matter: the intended chip-wide pool grants two reads and one
write per cycle, equivalent to 1024 read B/cycle and 512 write B/cycle.

**Existing DAM limitation:** the current model instantiates that pool separately
inside each partition, despite the monolithic geometry. No shared-pool runtime
switch exists. Report both the intended shared-pool lower bound and the bound
actually imposed by the partition-local pools, using each reader's physical
placement. Do not present the intended 1536 B/cycle aggregate as enforced by
this simulation. Shape-derived IO excludes any external-PMU spill traffic;
embedded MMU PMU spills fail explicitly. See `roofline-method.md` for sources.

Pre-measurement bounds from the compiled IO shapes:

| Logical tile M,K,N | Read MiB | Write MiB | FLOPs/B | Intended shared-pool minimum cycles | Intended roof FLOPs/cycle |
|---|---:|---:|---:|---:|---:|
|32,32,32|80|2|24.976|81,920|26,214|
|32,64,64|72|2|27.676|73,728|29,127|
|64,64,64|40|2|48.762|40,960|52,429|
|64,64,128|36|2|53.895|36,864|58,254|

The implemented partition-local memory lower bounds are 16,384, 16,384, 8,192,
and 8,192 cycles respectively. Combined with the compute bound, all four have
an implemented ideal ceiling of 131,072 FLOPs/cycle before routing/operator stalls.
None of these bounds is a completed-run measurement.

## Validation recorded so far

The initial full DAM sweep was stopped after two of six node models completed.
The user requested a synthesized PMU boundary to reduce generated simulator
code before continuing. The revised synthesized boundary passes six focused
correctness cases (retirement, backpressure, repeat, reconfiguration, ordering
and accumulator End). Registered occupancy bookkeeping removes the initial
FIFO scheduling conflict and restores steady one-tile-per-cycle throughput.
The strict read fixture remains a recorded, user-accepted performance deviation:
512 tiles, 509 one-cycle gaps and two four-cycle chunk-transition gaps, for
512/517 = 0.990 tiles/cycle. The extra token pipeline latency costs six cycles
across this fixture; it is not a correctness failure. The PMU context sweep completed30/30 cases with count/payload and boundary
checks passing; see `pmu-context-results.md`. All six baseline cases achieve
1.0 read tile/cycle. Four full GEMM tilings have resumed with O0 builds. There are still no completed
hardware GEMM timing measurements.

Existing scalar1 artifacts for the same top-left node class show the old MMU
group generated 26,298 C++ lines / 1,816,525 bytes, whereas the initial inlined
three-PMU group generated 2,441,182 lines / 254,745,366 bytes (93× lines, 140×
source bytes). Native objects were approximately 0.66 versus 32.91 MB, but the
Clang versions differed. These are simulator-code sizes, not synthesized area.
The old group had no PMUs; a standalone PMU group generates approximately
887,452 lines / 90,115,374 bytes. Native O2 compilation sampled in LLVM
MachineSinking consumed roughly 30 minutes per new MMU object. DAM's O2 default
differs from make lightning's O0; subsequent focused tests use O0.

The completed scalar1 hierarchy probe now generates 61,815 lines / 4,446,243
bytes for the MMU group and 790,321 lines / 80,491,672 bytes for the shared PMU
implementation. Combined, this is 852,136 lines / 84,937,915 bytes, about65%
fewer lines and67% fewer source bytes than the initially inlined group. The
generated header contains three independent `MOD_mkSynthBSV_PMU` instances.
This measures simulator source size, not hardware area; the idle probe is not
a functional GEMM test. Source hashes and sizes are retained in
`hardware-build/group-probe/sizes.json`.

- 23 compiler packing tests passed, including actual lowered GEMMs at logical
  tile16/32/64, static replay1/2/4, zero-search GEMM seeding, and all five configs.
- 11 fabric-capacity tests passed.
- All four full1024³ graphs compile with all16 complete MMU groups.
- A 128³ STeP numerical check passed; all four tilings also passed numerical
  checks at 512³ and at the requested 1024³ size against PyTorch.
- New group configuration encoding smoke passed: 616-bit group config,
  5287-bit AnyGroupConfig, within the8192-bit DAM envelope.
- PMU status interfaces compile. Full scalar1 DAM model build/runtime validation
  and measured performance results are still in progress.
- Full-size reader reshapes require chunk sizes up to2048. The existing8-bit
  configuration and matching operator counters were widened to16bits. A hardware
  regression passed chunk sizes128,255,256,257,512,2048,65535, including two
  consecutive chunks, output backpressure, stop tokens, completion and reconfiguration.

## Reproduction

From the worktree root, after initializing pinned submodules and generating
STeP protobufs:

```sh
CARGO_NET_OFFLINE=true cargo build --manifest-path hwsim/Cargo.toml --release --bin pnr
python3.11 investigations/mmu-three-buffer/sweep.py
```

The runner writes under `example/out/mmu-three-buffer/sweep/`. It retains
compilation logs, generated PackedConfigs/placement, run manifests, hardware
logs and completion reports. `result.json` and `results.json` contain results
only after validation. Historical configs referencing MATMUL_0PRE_0POST must
be regenerated. The separate native Rust fabric model rejects this new group;
the intended backend is the rebuilt Bluespec DAM model.

## Minimum-traffic tiling follow-up

The initial32×32×32 timing run was aborted at the user's request; partial
traces show about23.8% issue utilization and are not completed-run results.
The selected1024×128×256 logical tiling reduces reads from80MiB to4MiB,
with2MiB output writes. See `tiling-study.md` for per-buffer capacity proof
and full-size numerical validation.

Its unchanged-flow hardware run reached roughly92% cumulative issue utilization
near94% MAC progress, then failed on the final operand stop-token mismatch.
No completed GEMM timing is claimed. The mismatch originates in shared-weight
Parallelize lanes, upstream of the PMUs; a compiler metadata correction is
being tested. `issue67-comparison.md` shows that issue67's recurring singleton
replay gaps are absent in this eight-tile activation-chunk configuration.

## PR68 full-run result and output-tail investigation

PR68's frontend terminal normalization replaced the temporary guarded downtiler
workaround. Its parser and dataflow regressions pass. The minimum-traffic
M1024/K128/N256 run now completes:26,948 cycles,4,096 writer payloads,one End,
16 verified three-buffer MMU groups. Steady-state operand throughput is99.98%;
end-to-end compute utilization is60.80%. See `output-tail.md` for the distinction,
roofline assumptions, port-level route evidence, and placement experiments.

The first placement-only candidate was rejected:28,361 cycles. It lowered
reduction-cone shared-link load but lengthened the final formatter/writer route,
exposing a14-credit round-trip bottleneck. The short-egress correction is being
measured separately. None of these experiments rebuilds the six hardware models.

The short-egress placement completed: **25,103 cycles, 65.27% end-to-end utilization**.
Writer span fell **32.96%** to5,550 cycles; total runtime fell6.85%. See
`placement-comparison.json` and `output-tail.md` for the controlled comparison.

## M512 overlap result

M512/K128/N256 with the exact improved placement completes in **22,245 cycles**
(**73.65% end-to-end utilization**). Compute overlaps the first output drain;
the exposed suffix falls58.6%, and runtime falls11.39% against placed M1024.
Reads are6MiB instead of4MiB; writes remain2MiB. See `overlap-m512.md`.

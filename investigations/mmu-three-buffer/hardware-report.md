# Experimental MMU hardware

The active group is `MATMUL_2BUF_1BUF`, with configuration fields and physical stages `pmu1` (0), `pmu2` (1), `mmu1` (2), `cu1` (3), and `pmu3` (4). All three buffers instantiate `mkMemoryUnit` independently. Each owns the unchanged PMU on-chip BRAM/metadata structures: 128 sets of 8 tile frames, or 1024 tiles. No Parameters capacity constants changed.

The group uses six existing per-port pipeline FIFO boundaries. Its egress is boundary 5. Scheduler reconfiguration updates all five units atomically, and completion requires all five end-token-dequeued signals plus the existing transport-idle condition. Diagnostic done output includes all five units.

Normal group interconnect traffic, including output-buffer token feedback to the same group, is unchanged and allowed. The following restrictions apply only to PMU memory-routing ports.

Embedded PMUs disable every neighbor flag and receive no remote inputs. No real remote output is silently drained: a non-consuming `has_remote_output` status method observes BFS allocation, response, deallocation, update, remote read, and NoC queue occupancy, and the group fails on any remote or neighbor-data output. The monitor never dequeues memory traffic or changes its scheduling. Off-chip service grants are False; an attempted spill/read requiring off-chip credit fails explicitly. This deliberately adds no unaccounted off-chip bandwidth. The PMU module still contains its standard backing-storage structures, but embedded buffers may use only on-chip capacity. Under SYNTHESIS the diagnostic failure rules are absent and unsupported requests remain backpressured.

The group source/package/interface/module name, shared config/tag/typeclass cases, MMU scheduler type, and ModernHeteroSystem instantiation/config dispatch were updated. MultiChipSystem imports the new package. `res/validate_program.py` knows all five slots. Historical generated test/example sources using the old tag are not migrated; compiler output must be regenerated for this experiment.

DAM backend `source_files` already includes all BSV under src and hashes paths/content, so the source rename and config changes invalidate model identities without a new cache special case. DAM's existing 8192-bit configuration envelope is unchanged. The parent is responsible for fresh compiler-generated instructions and complete DAM build/run validation.

## Verification

`MatmulThreeBufferConfigTest.bsv` compiled, linked, and ran successfully: `PASS MMU three-buffer instruction encoding: group=616 bits, any=5287 bits`. It verifies the new tag, stream/order/placement accessors, and round trip through the DAM-sized 8192-bit envelope. Python syntax validation of `validate_program.py` also passed.

Scalar16 BSC group compilation passed typechecking and reached scheduling; it was stopped to switch to the production scalar1 width after replacing consuming diagnostics with read-only queue monitoring. The final read-only status interfaces in `BSV_PMU.bsv` and `ReconfigurableMemoryUnit.bsv` compiled successfully with BSC (exit 0; `hardware-build/status-interface-check.log`). The config smoke executable was rerun successfully. The parent is performing the actual scalar1 full-group elaboration as part of the production DAM cache build, avoiding a duplicate expensive standalone build. Final full-system runtime completion remains the parent’s validation responsibility. Build artifacts, exact command and diagnostic log are under `hardware-build/`. Compilation requires `LC_ALL=C`, `-cpp`, and `-Xcpp -Wno-invalid-pp-token` on this macOS installation. This report will be updated with final status.


## Large TiledReshape chunk fix

The full 1024 workload emits chunk sizes up to 2048; the previous `UInt#(8)` encoding and counter state could not represent these values. `TiledReshapeConfig.chunk_size`, the operator's `chunk_size` and `count_this_rank` registers, and its `next_count_this_rank` wire now consistently use `UInt#(16)`. Row/column dimensions remain unchanged. Only these four production declarations changed for this fix; no root-worktree changes were copied.

`TiledReshapeWideChunkTest.bsv` compiled, linked, and passed seven cases: 128, 255, 256, 257, 512, 2048, and 65535. Each case sends two complete chunks with output acknowledgment only every third cycle, verifies the promoted stop token exactly at each chunk boundary, checks the terminal end marker and completion, then reconfigures for the next case. All seven explicit PASS markers were checked (Bluesim's process exit code alone is insufficient to distinguish `$fatal`).

The MMU config smoke was rebuilt and rerun after widening, passing with group=616 bits and AnyGroupConfig=5287 bits. The union width remains unchanged because a larger configuration variant determines its width.

Exact compiler command lines are preserved in `hardware-build/reshape-wide/command.txt` and `hardware-build/config-test/command.txt`. Exact compile/link/run command sequences are in their `verify.sh` files. From the worktree root, reproduce with:

```sh
sh investigations/mmu-three-buffer/hardware-build/reshape-wide/verify.sh
sh investigations/mmu-three-buffer/hardware-build/config-test/verify.sh
```

Results are in `hardware-build/reshape-wide/run.log` and `hardware-build/config-test/run.log`. Production sources were frozen before the parent restarted the full model builds.

## PMU synthesis boundary prototype

`SynthBSV_PMU.bsv` introduces `(* synthesize *) mkSynthBSV_PMU` with fixed-width runtime ports (`PMUCoord` x/y, neighbor-mask bits, stage-position bits). Each instance still instantiates the unchanged full `mkBSV_PMU`, retaining all existing banks, off-chip/neighbor functionality, small pools, replay, accumulation, shuffle, and geometry. This shares generated implementation code, not storage or runtime state.

A transparent interface export did not compile: separate configuration methods exposed scheduling cycles. The successful wrapper instead receives one `SynthPMUConfig` transaction covering ordinary configuration, small-pool parameters and optional shuffle. Internal rules apply the ordinary/small pair, then optional shuffle, and acknowledge completion. The caller cannot submit another configuration until the acknowledgment is consumed. Stream gating uses a dedicated transaction-busy register rather than configuration FIFO occupancy to keep internal application out of exported handshake dependencies.

Each data/token ingress and egress has a two-entry FIFO. Always-ready ingress methods admit only when space exists and pulse `accept` only on admission. Internal presentation and accepted-dequeue are separate rules. Output capture acknowledges the core only when the output FIFO has room. The outer output acknowledgments dequeue only existing beats. Configuration requires all four queues empty; no queue is cleared or discarded. `streams_empty` includes all four queues plus configuration-busy state, and MemoryUnit uses it in completion. The unused combinational `is_active` diagnostic is not exported through this synthesis interface; the original core interface remains unchanged.

Core-side experimental scheduling changes were reverted. The final BSV_PMU diff remains only the earlier non-consuming `has_remote_output` addition. No arbitrary conflict/urgency annotations were introduced.

Standalone scalar1 BSC compilation succeeded (exit 0), producing `hardware-build/synth-pmu/mkSynthBSV_PMU.ba` (27 MB). Its eight never-fire warnings are exclusively generated out-of-bounds branches; the transient accumulation-drain never-fire warning from a direct Commit export disappeared with the two-entry adapters. `streams_empty` is always ready; `configure` requires no active transaction and all queues empty; `configuration_applied` is guarded by the acknowledgment FIFO. Exact invocation and exported schedule are in `hardware-build/synth-pmu/command.txt` and `mkSynthBSV_PMU.sched`.

The first ordinary `mkSizedFIFOF(2)` adapter serialized capture and acknowledgment because explicit `notEmpty`/`notFull` scheduling produced opposite enqueue/dequeue ordering edges. It returned all 512 tiles but only at II=2. The final adapter uses `mkUGSizedFIFOF(2)` storage with a separate registered two-bit occupancy, updated by enqueue/dequeue pulses. Both operations can occur concurrently at occupancy one. Simulation assertions check occupancy 0..2, no empty dequeue, and no full enqueue. The exported schedule now has no output-ack blocker on `capture_data`. Capture rules also require an actually valid core output.

The final generated shared PMU implementation is **790,321 lines / 80,491,672 bytes**, versus approximately 2.44 million lines / 255 MB for the previous three-PMU-inlined MMU group translation unit. This is the finalized file size after native code generation; earlier partial-file measurements are superseded. The parent owns final full-group code size and independent-instance checks.

All six focused correctness regressions passed with scalar1 native O0: retirement without backpressure (128 outputs), retirement with backpressure (128), repeat4 with backpressure (512), delayed input-End completion followed by Shuffle reconfiguration, 768 ordered replay outputs, and accumulator End retirement. The unmodified strict read-II1 fixture remains **FAILED**: all 512 tiles return, 509 inter-tile gaps are one cycle, and two gaps are four cycles. Tile indices 127→128 and 383→384 account for six extra cycles; first/last cycles are 779/1296, span 517, reported throughput 0.990 tiles/cycle. The user explicitly accepted this bounded chunk-transition performance deviation before larger-scale testing. This is not a claim that the original strict throughput regression passes.

Read-only Bluesim register tracing explains the first gap: the terminal load issues at time 9030, the next reference appears in registered token ingress at 9040, lookahead becomes valid at 9050, and retirement restarts the load at 9070. Added token transport registers miss the immediate lookahead-chaining opportunity. Tracing used the existing executable, with no production or fixture edits; scripts/logs are `hardware-build/synth-pmu/trace-handoff.{tcl,log}`.

Reproduce the focused suite from the worktree root:

```sh
python3 investigations/mmu-three-buffer/run_pmu_boundary_tests.py --bsc /Users/konstantinhossfeld/bluespec_compiler/bin/bsc --case read_ii1
python3 investigations/mmu-three-buffer/run_pmu_boundary_tests.py --bsc /Users/konstantinhossfeld/bluespec_compiler/bin/bsc --case retirement --case retirement_backpressure --case retirement_repeat --case input_completion --case replay_order --case accum_end
```

The first command exits 1 for the documented performance deviation; the second exits 0 with all six PASS markers. Provenance-aware results, exact compile/link/run commands and logs are under `hardware-build/synth-pmu/regressions/runs/29ebd69a974ea96d55358b891eac952ea9a019757306c33173a2be83a8a42466/`; full source/tool manifests are under `regressions/manifests/`. Primitive unguarded FIFO empty-dequeue warnings appear before the test banner at initialization; no boundary occupancy assertion fires during these tests. Their initialization provenance is under independent review. Production sources remain frozen, and this agent has not launched a full model build.

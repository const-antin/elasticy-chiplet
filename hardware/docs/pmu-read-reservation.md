# PMU read response space and issue #40

A local BRAM read could issue in the same cycle that the preceding response filled the last load-buffer slot. If the local consumer then stopped accepting data, the new BRAM response remained pending. Hosted neighbor reads also need BRAM port B and wait for that pending response to clear, creating a deadlock when the blocked local consumer depends on the neighbor's response.

The fix requires room for both the preceding response and the newly issued read. Incoming NoC and off-chip responses cannot take the reserved slot while a local BRAM read is pending. The existing eight-entry load buffer is unchanged; no new buffer is added, and admission does not depend combinationally on downstream acknowledgement.

## Focused regression

Run from `elasticy/`:

```sh
make lightning TOPFILE=test/SMU/PMUNeighborBlockedLocalReadTest.bsv TOPMODULE=mkPMUNeighborBlockedLocalReadTest NPROC=2
make lightning TOPFILE=test/PMUReadIssueIntervalTest.bsv TOPMODULE=mkPMUReadIssueIntervalTest NPROC=2
```

The new test stores a hosted neighbor tile and a 16-tile local stream, then withholds local output acknowledgements before requesting the hosted tile. Before the fix it times out after 1,000 cycles; with the fix the correct terminal neighbor response arrives in three cycles. Inspect PASS/FAIL output because Bluesim `$fatal` can return shell status zero.

The read interval test passes 512 correct outputs, with all 511 output gaps exactly one cycle.

## Original workload

The historical reproduction in issue #40 used four chiplets, GRID_N=3, and one-bit scalars. Pinned main `fc268e3d099ead413d10fbbd2378f62897406432` already includes the remote-chain terminal fix from migrated PR #43 (formerly PR #34). The remaining read backpressure deadlock prevented verification beyond 512 correct replay outputs.

The saved fixture required instruction-schema migration and compatibility translation of 20 rank-zero Flatten operations to rank one, preserving the old guarded stop-token semantics. The testbench used the original direct-file BDPI reader with the original real inputs. Query group 136 and the original placement were preserved. No workload buffer was added. These compatibility adaptations were identical for the main baseline and this candidate.

With the reservation fix, the original replay reaches 4,018 outputs by 30,000 cycles. Every emitted payload, stop token, and tile stop token matches the FIFO-of-sets oracle; no foreign payload or downstream BinaryMap mismatch occurs. The run reaches its configured cycle limit, so this establishes a passing prefix beyond the historical failure, not full-workload completion. See `test/results/issue40/replay-prefix.json` for counts and hashes.

Cross-PMU accumulation addressing is tracked separately in issue #54; this fix does not implement it.

## Shuffle validation

All 38 production memory-unit wrapper shuffle cases with logical size at most 256 pass payload, ordering, boundary, completion, and resident throughput checks. Input and output cycle spans show no regressions relative to the saved main wrapper sweep. This includes fanout 1/2/4, backpressure, random cases, and local off-chip spill. See `test/results/issue40/shuffle-comparison.json`. These are wrapper tests, not the separate 16-chiplet DAM shuffle sweep.

The standard DAM throughput comparison uses the existing runner's mocked zero tensor inputs and checks expected counts and payloads. It cannot detect permutations of identical zero tiles. The original replay uses real input data; the shuffle wrapper tests use distinct payloads and an independent ordering oracle. Native compilation uses O0 to reduce build time; measurements compare simulated cycle spans rather than wall time.

## Standard throughput snapshot

56/88 standard DAM sweep cases through 256 have passed correctness checks at this snapshot. Of 74 measured target-port rates, one is slower: the four-tile baseline at storage limit 2 adds two read cycles (159 to 161, approximately 1.2%). The one-tile chunk-accumulation cases at both storage limits also add two cycles on their non-target read port. All other measured rates are unchanged or faster. The remaining sweep cases continue in the background. See `test/results/issue40/throughput-comparison.json`.

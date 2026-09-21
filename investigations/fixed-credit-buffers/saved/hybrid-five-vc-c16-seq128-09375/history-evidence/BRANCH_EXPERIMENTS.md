# Targeted program-only branch experiments

All candidates use the unchanged 70e7237 hardware model, 14 credits, internal
PipelineFIFOFs, eight contexts, and the original 15104-reader-tile workload.
Reference: feedback-near, critical-window readers .5928/.5930, 36515 execution cycles.

| Candidate | Change | Reader104 / reader120, cycles10000–15000 | Status |
|---|---|---|---|
| placement-packed-addend | Pack Repeat1 stop adjustment into g122 before Accum and UnaryMap into spare g131 slot; exchange g131/g117 sites | .2424 / .2496 | Regressed; pruned after full window |
| placement-packed-fixed-sites | Same packing, retain original sites | .4820 / .4816 | Regressed; pruned after full window |
| placement-fork-fifo | Route early g118→g119 arm through unused g122 PMU, port2 | .2748 / .2808 | Regressed; pruned after full window |
| placement-multiplier-fifo | Route early g116→g129 arm through unused g125 PMU, port1 | .5928 / .5928 | Window neutral; final phase stalled, rejected |

No regressed candidate was installed as a replacement. Pruned runs are incomplete
and carry no full-run correctness claim. The first packing trial combined packing
and relocation; the fixed-sites ablation separates that relocation effect.

Packing precondition check passed on all15104 input tiles:7552 closed rank-one
groups, no unfinished group at End, and no stop-tag overflow. The proposed transform
keeps arithmetic order. This precondition alone does not establish the compiled
candidate's full-stream equivalence.

The fork FIFO worsened the addend's mean lateness from2.61 to20.85cycles relative
to the feedback operand, and late fraction from65.72%to94.88%. g129 still emitted
exactly6cycles after its last input. The extra transport/PMU path did not provide
an application speedup. This does not identify an isolated PMU II regression;
the separate isolated PMU recovery test passes.

Artifacts: each `example/out/issue52-study/grid-n2/upstream-placement-*` contains
BSV, channel map, experiment metadata, encoder log and instructions. Run directories
under `reverted_s1_c8` contain fixed-window results and explicit `PRUNED.json` markers.
`packing-boundary-check.json` and `fork-fifo-critical-events.json` hold detailed checks.

Multiplier FIFO: all7553 buffered messages (7552tiles plus End) match the original
multiplier stream exactly at both FIFO input and output. All original mapped
streams match except channels709,710,714,715,718 in the final g143→g144→g145→
g146→g147→g148 chain, which never emitted. Sinks118/134 ended; sink190 did not.
The run was stopped after extended inactivity. This identifies a phase-retirement
interaction requiring separate investigation; it does not establish an isolated
PMU throughput defect. No hardware fix or production change was made.

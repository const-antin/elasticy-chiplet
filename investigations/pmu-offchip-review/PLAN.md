# PMU native review package implementation plan

**Goal:** Make the two historical PMU failures independently reviewable and reproducible, with separate patches for current main.

**Architecture:** Preserve the executed harnesses and full source closure. Build only in a fresh output directory. Parse actual failure markers and physical traffic, then calibrate migration timing from observer events before applying the public NEXT_SET stimulus.

**Constraints:** No local native build or simulation in this session; no production source edits; no GitHub writes. Main-based native reruns and the full 1152 gate are pending. The source archive contains no compiled objects.

- [x] Generate historical and main-based stacked patches; verify clean main application and source hashes.
- [x] Package the exact 408-file historical source closure and independently verify every archived file.
- [x] Write parser tests using archived native RED/GREEN logs, including setup failure and absent physical traffic.
- [x] Implement import-safe portable build/run CLI and timing calibration; run the semantic tests.
- [ ] Document commands, evidence scope, source hashes and short excerpts; obtain independent review.

Review focus: Bluesim may exit zero after `$fatal`; setup failure must never count as behavioral RED; grants must never replace actual physical transactions; raw v2p kind is bit 10 rather than the Maybe validity bit 11; a queued patch at the mapping flip can observe post-rule `evicting=False` while the map is still on-chip.

# Historical pull request archive

This portable archive preserves source pull requests as historical records. It does not recreate native GitHub pull requests or change their original state. Original source URLs and author/date metadata are retained. All source-authored text is escaped and quoted as data.

| Repository | PR | State | Title |
| --- | --- | --- | --- |
| const-antin/elasticy | [#34](const-antin/elasticy/34/README.md) | open | Fix PMU remote chain metadata and accumulator residency under spill pressure |
| const-antin/elasticy | [#31](const-antin/elasticy/31/README.md) | open | Fix nonparallel PMU accumulation across virtual pages |
| const-antin/elasticy | [#30](const-antin/elasticy/30/README.md) | open | Pipeline readers and writers for one transfer per cycle |
| const-antin/elasticy | [#29](const-antin/elasticy/29/README.md) | open | Execute configurable unary sequences using the CU accumulator |
| const-antin/elasticy | [#28](const-antin/elasticy/28/README.md) | open | Stream ragged extents and KV lengths from metadata memory |
| const-antin/elasticy | [#27](const-antin/elasticy/27/README.md) | merged | Fix MoE instruction capacity and stream termination on unified IO |
| const-antin/elasticy | [#26](const-antin/elasticy/26/README.md) | open | Integrate optimized single-lane DAM Bluesim models |
| const-antin/elasticy | [#25](const-antin/elasticy/25/README.md) | merged | Replace MU operator bank with a shared bufferless datapath |
| const-antin/elasticy | [#24](const-antin/elasticy/24/README.md) | merged | Unify BSV readers and writers behind a shape-aware address stream |
| const-antin/elasticy | [#13](const-antin/elasticy/13/README.md) | merged | Fix deadlock watchdog false positive from sparse activity sampling |
| const-antin/elasticy | [#6](const-antin/elasticy/6/README.md) | merged | Fix PMU rank-3 accumulation deadlock + ragged output (GH #5) |
| const-antin/elasticy | [#4](const-antin/elasticy/4/README.md) | merged | Decouple producer output / consumer input ports in the VC interconnect |
| const-antin/elasticy | [#1](const-antin/elasticy/1/README.md) | merged | Feature/preempt with handshake system test |
| const-antin/elasticy-compiler | [#11](const-antin/elasticy-compiler/11/README.md) | open | Fuse unary chains into configurable temporal CU programs |
| const-antin/elasticy-compiler | [#10](const-antin/elasticy-compiler/10/README.md) | open | Emit file-backed ragged metadata and fuse KV length readers |
| const-antin/elasticy-compiler | [#9](const-antin/elasticy-compiler/9/README.md) | merged | Integrate eager MoE routing fixes with unified address codegen |
| const-antin/elasticy-compiler | [#8](const-antin/elasticy-compiler/8/README.md) | closed | Fix eager MoE routing and buffer boundaries in DFSIM |
| const-antin/elasticy-compiler | [#7](const-antin/elasticy-compiler/7/README.md) | closed | Fix eager MoE routing and buffer boundaries for sequence/TP DFSIM |
| const-antin/elasticy-compiler | [#6](const-antin/elasticy-compiler/6/README.md) | open | Move payload operators to CU for the shared meta datapath |
| const-antin/elasticy-compiler | [#5](const-antin/elasticy-compiler/5/README.md) | open | Emit unified BSV address streams for every reader and writer kind |
| const-antin/elasticy-compiler | [#3](const-antin/elasticy-compiler/3/README.md) | merged | Decouple src/dst ports: local per-group port assignment |
| const-antin/elasticy-compiler | [#2](const-antin/elasticy-compiler/2/README.md) | merged | Merge updated nodes with packing |
| const-antin/elasticy-compiler | [#1](const-antin/elasticy-compiler/1/README.md) | merged | Updated to support dynamic tile sizes |
| stanford-ppl/step_tl | [#29](stanford-ppl/step_tl/29/README.md) | merged | Integrate combined eager MoE and sequence/KV parallel runners |
| stanford-ppl/step_tl | [#28](stanford-ppl/step_tl/28/README.md) | closed | Attach eager-merge Qwen MoE to sequence and tensor parallel layers |
| stanford-ppl/step_tl | [#27](stanford-ppl/step_tl/27/README.md) | closed | Attach eager-merge Qwen MoE to combined attention and TP layers |
| stanford-ppl/step_tl | [#26](stanford-ppl/step_tl/26/README.md) | open | Migrate FlashDecode to general Scan with independent KV readers |
| stanford-ppl/step_tl | [#25](stanford-ppl/step_tl/25/README.md) | merged | End to end layer to hwsim |
| stanford-ppl/step_tl | [#24](stanford-ppl/step_tl/24/README.md) | merged | End to end layer |
| stanford-ppl/step_tl | [#23](stanford-ppl/step_tl/23/README.md) | merged | Hwsim |
| stanford-ppl/step_tl | [#22](stanford-ppl/step_tl/22/README.md) | merged | clean up branches |
| stanford-ppl/step_tl | [#21](stanford-ppl/step_tl/21/README.md) | merged | Integrate new Reshape &amp; RetileStreamify that aligns with the definition presented in the paper |
| stanford-ppl/step_tl | [#20](stanford-ppl/step_tl/20/README.md) | merged | Simulate ws gemm |
| stanford-ppl/step_tl | [#19](stanford-ppl/step_tl/19/README.md) | merged | Simulate MoE for GEMV (with reassemble and memory(revet)) |
| stanford-ppl/step_tl | [#18](stanford-ppl/step_tl/18/README.md) | merged | Add Accum(retilerow) and RetileStreamify |
| stanford-ppl/step_tl | [#17](stanford-ppl/step_tl/17/README.md) | merged | improve usablity of logging |
| stanford-ppl/step_tl | [#16](stanford-ppl/step_tl/16/README.md) | merged | Fixed bug in simulator and made input stationary passing |
| stanford-ppl/step_tl | [#15](stanford-ppl/step_tl/15/README.md) | merged | Add ws_v1 debug |
| stanford-ppl/step_tl | [#14](stanford-ppl/step_tl/14/README.md) | merged | fix bug in reassemble and broadcast, add more test for dyn ops, add consumer context |
| stanford-ppl/step_tl | [#13](stanford-ppl/step_tl/13/README.md) | merged | Weight stationary v1 |
| stanford-ppl/step_tl | [#12](stanford-ppl/step_tl/12/README.md) | merged | Add init and new nodes  |
| stanford-ppl/step_tl | [#11](stanford-ppl/step_tl/11/README.md) | merged | Add serialization and deserialization for FlatReassemble |
| stanford-ppl/step_tl | [#10](stanford-ppl/step_tl/10/README.md) | merged | Remove ExpandRef |
| stanford-ppl/step_tl | [#9](stanford-ppl/step_tl/9/README.md) | merged | Fix reassemble_rank name |
| stanford-ppl/step_tl | [#8](stanford-ppl/step_tl/8/README.md) | merged | handle nodes with multiple input for broadcast infer |
| stanford-ppl/step_tl | [#7](stanford-ppl/step_tl/7/README.md) | merged | Update Flatten |
| stanford-ppl/step_tl | [#6](stanford-ppl/step_tl/6/README.md) | merged | Add flatten and initial version for input-stationary (shapes checked) |
| stanford-ppl/step_tl | [#5](stanford-ppl/step_tl/5/README.md) | merged | Try to fix shape |
| stanford-ppl/step_tl | [#4](stanford-ppl/step_tl/4/README.md) | merged | Add prooperties and functions for new ops |
| stanford-ppl/step_tl | [#3](stanford-ppl/step_tl/3/README.md) | merged | Add nodes |
| stanford-ppl/step_tl | [#2](stanford-ppl/step_tl/2/README.md) | merged | Gina |
| stanford-ppl/step_tl | [#1](stanford-ppl/step_tl/1/README.md) | merged | Merge |

Raw JSON collections were exported with paginated GitHub API requests. Local patches use retained source Git objects; original SHAs and patch availability are recorded per PR.


## Completeness

52 PRs: 13 RTL, 10 compiler, 29 frontend; 11 open, 37 merged, 4 closed without merge. All 52 include detailed metadata, complete local commit history and binary-capable diffs. Collections contain 1 conversation comment, 0 reviews, 0 inline review comments, 99 issue events and 690 timeline events.

GitHub patch/diff downloads succeeded for 50 PRs. GitHub size limits blocked RTL #1 and frontend #23; complete local diffs and patch series cover both. RTL #1 exceeds the API 250-commit cap; its complete 532 commits are retained in `commit-history.json`. See [completeness.json](completeness.json), [manifest.json](manifest.json), and [enrichment-status.json](enrichment-status.json).

`source.patch` is a Git format-patch series (merge commits are represented in full commit history); `source.diff` preserves the exact aggregate change including binaries. SHA-256 checksums cover every archive file.

The two largest historical commit patch series are losslessly compressed as `source.patch.gz`; plain aggregate `source.diff` remains available.

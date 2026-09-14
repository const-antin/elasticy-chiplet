# Historical pull request: const-antin/elasticy #24

<pre>Unify BSV readers and writers behind a shape-aware address stream</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy/pull/24

Author: const-antin  
State: merged  
Created: 2026-09-10T05:15:14Z  
Updated: 2026-09-11T17:16:17Z  
Closed: 2026-09-11T17:16:17Z  
Merged: 2026-09-11T17:16:16Z

## Description

<pre>## Summary

Replace the separate BSV linear, dynamic/pulse, indexed/random, KV, SelectGen and metadata reader/writer engines with one `mkAddressStream` implementation. Legacy constructor names remain thin configuration adapters.

- Configure shape, byte base/strides, useful bits per beat and tagged Self/Pulse/Address/KV start modes; transport raw Tile payloads without selector-specific value types or token policy.
- Derive only the active input/output selectors; unused ports remain Invalid. Preserve unrelated traffic and independent control/write-data handshakes.
- Share address walking, ragged extent handling, physical/logical boundaries, EOF and backpressure. Validate overflow and malformed stream configurations.
- Add an addressed hex-file simulation backend. Export external memory request/response interfaces through the IO wrapper, IO group, ModernHeteroSystem, MultiChipSystem and ChipletSystem.
- Preserve delayed/simultaneous memory credits. Literal sources and EOF do not consume memory credits. Prevent credit snapshots from starving scheduler configuration.

## Stack and companion changes

This is intentionally a one-commit PR against `codex/dam-bluesim-backend` (7c9e364), the exact existing base. It is not a claim that the underlying integration work has landed on main.

Compiler companion: https://github.com/stanford-ppl/hwsim/pull/5 (`bef42c5`), emitting Tag_AddressStream for every relevant IO node, including SelectGen/metadata, byte-correct KV access, zero-stride selector repeats and non-square random transposes.

Parent integration: https://github.com/const-antin/elasticy-integrated/pull/11 (`8f7111e`), pinning both implementation commits.

Following explicit user approval, the hwsim base `38e8cd4` and parent base `3470c08` are published as `codex/unified-rda-reader-base` in their respective repositories. The parent's pre-existing step_tl pin `4614fe4` is also published as `stanford-ppl/step_tl:codex/unified-rda-reader-dependency`. No prerequisite contents or pins were changed. These snapshots are not a claim that the underlying work has landed on main.

## Verification

On the committed implementation, completed during this task:

- Core runner: 16 tops, comprising 9 positive suites and 7 expected configuration/protocol rejections. Includes nested/trailing/empty ragged subtrees, overflow and EOF handling.
- Wrapper/backend tests: optional/remapped ports, independent write streams, delayed grants, simultaneous credit consumption, literal count/EOF with no grants, addressed file writes, 128-bit selector payloads and ragged file loading.
- Existing throttled KV regression: 48 physical beats, one End.
- Actual IO-group scheduler smoke: applies unified config and exchanges an external request/response; apply_scheduler_config has no blocking rule in the checked schedule.
- External-memory wrapper: Verilog emitted with SYNTHESIS; memory interfaces remain present and file-backend calls are absent.
- Single-chip/multi-chip/chiplet memory reexports: package/type check (`-no-elab`).
- Companion codegen tests: unified_address_stream 8/8, packed_codegen 10/10, codegen_config 6/6. Generated BSV instantiates actual cores for 12 selector beats, 24 KV write beats, and six non-square transpose beats each for random reads/writes. Real scan protobuf IO configs and tiny-linear packed configs also compiled.
- Before PR creation: reran static/mode core simulations, the 8 Rust unified tests and the compiled generated-BSV fixture; all passed. Diff check clean.

Reproduction commands and contracts are in `docs/address-stream.md` and `src/System/README.md`; compiler commands are in the companion's `docs/unified-address-codegen.md`.

## What still needs to be done

- [x] Publish/link the companion compiler and parent PRs and the explicitly approved prerequisites.
- [ ] Review/integrate the prerequisite bases and coordinate this PR with its companions; retarget when prerequisites land. If commits are rebased/squashed, update the parent gitlinks to the resulting SHAs.
- [ ] Attach the real RDA memory implementation to the exposed interfaces. This PR supplies attachment points, not a memory controller. Service read responses on the issuing port; writes commit on request acceptance.
- [ ] Perform full-system elaboration/scheduling and representative full-model numerical validation with the real backend. The group and wrapper checks above do not establish whole-model equivalence. A larger decode parsing attempt was blocked by Symbolica's concurrent-instance licensing restriction.
- [ ] If required, extend beyond one outstanding read and define response tags/ordering for concurrent requests.
- [ ] If required, encode in-beat dimensions to support narrow transposed beats. They are explicitly rejected today rather than silently corrupted; full physical-tile transpose is supported.
- [ ] Migrate hand-authored multi-beat KVWrite configurations to the unified shape-aware form. The old KVWrite record does not contain enough physical-shape information to reconstruct every cache layout.
- [x] Publish and verify remote availability of the parent's pinned step_tl commit 4614fe4.
- [ ] Resolve the remaining inherited recursive-checkout issue: the unchanged Chang-Tun-Yu/elasticy_fpga remote is inaccessible to the current account via both API and SSH. No dependency pin was silently replaced.

The deeper bsc-contrib, hwsim/bluespec, both step_perf_ir versions under hwsim/step_tl, and step_tl/step-perf plus its own step_perf_ir pin were checked and are remotely available. Their gitlinks are unchanged by this rewrite.

No merge or force-push has been performed. The isolated worktrees are retained for review follow-up.
</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

- 2026-09-11T17:16:16Z — const-antin — merged

- 2026-09-11T17:16:17Z — const-antin — closed

## Raw data and patches

- [comments.json](comments.json)
- [commits.json](commits.json)
- [events.json](events.json)
- [files.json](files.json)
- [patch-provenance.json](patch-provenance.json)
- [pull.json](pull.json)
- [review-comments.json](review-comments.json)
- [reviews.json](reviews.json)
- [source.diff](source.diff)
- [source.patch](source.patch)


`source.diff` is a binary-capable, full-index merge-base-to-head diff. `source.patch` contains commit patches for the same range. `patch-provenance.json` records exact source SHAs. Original JSON preserves additional metadata.

## Detailed timeline

- 2026-09-10T05:00:29Z — Konstantin Hoßfeld — committed
- 2026-09-10T05:20:01Z — const-antin — cross-referenced
- 2026-09-10T05:21:28Z — const-antin — cross-referenced
- 2026-09-11T17:16:16Z — const-antin — merged
- 2026-09-11T17:16:17Z — const-antin — closed

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.

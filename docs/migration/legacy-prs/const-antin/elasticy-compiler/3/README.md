# Historical pull request: const-antin/elasticy-compiler #3

<pre>Decouple src/dst ports: local per-group port assignment</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy-compiler/pull/3

Author: const-antin  
State: merged  
Created: 2026-07-15T22:55:56Z  
Updated: 2026-07-15T22:57:32Z  
Closed: 2026-07-15T22:57:32Z  
Merged: 2026-07-15T22:57:32Z

## Description

<pre>## What

Remove the constraint that a channel's **producer output port must equal its consumer input port**. Port assignment is now a purely **local, per-group** problem instead of a global one.

## Why

`port_assignment::assign_ports` colored each cross-group channel with a single port shared by both endpoints (`edge_color_bipartite_k`), forcing producer-out-port == consumer-in-port. That made port assignment a **global bipartite edge-coloring** problem — needing temporal-conflict / Kempe-chain repair — and split otherwise-valid packings in `ensure_port_safe`.

The equality was never a hardware requirement: the interconnect routes `targets[out_port] = GlobalPortID{ dst_sid, pid }` with an **arbitrary** destination `pid` (each tile has separate `NUM_PORTS` recvs/sends — see `Reconfigurable_PMU_3META_COMPUTE.bsv`).

## Changes

- **`port_assignment.rs`** — rewrote `assign_ports` as a **local, per-group interval-graph lane coloring**. A cross-group edge's output lane (`ch_to_port`) and input lane (`ch_to_dst.1`) are chosen independently per group. Deleted the Hopcroft-Karp / bipartite / temporal-conflict / Kempe machinery. Strictly more permissive — no previously-feasible packing regresses (it packs at least as tightly, usually tighter).
- **`packed_codegen.rs`** — the config builders used `ch_k` (output lane) for **both** input and output lookups, which would silently miscompile cross-group edges once ports decouple. Node **inputs** now resolve through `in_lane` (= `ch_to_dst.1`), **outputs** through `ch_k`. Internal channels are identical in both maps, so it's a no-op there. (`collect_mmu_cfg_for_group` already did this for inputs.)

Net: **+308 / −835 lines**.

## Verification (compile flow; no Bluespec sim)

- `cargo build`: clean (warnings only).
- `kernel_oc_kernel::test::lin_ragged` (4 examples; exercises MMU/IO/PMU/Broadcast/Repeat): **passes**, writes all `PackedConfigs.bsv`, no panics, `validate_port_intervals` (always-on) never fires.
- **Decoupling confirmed emitted:** 24 / 72 routed output ports have `out_port != pid` — impossible under the old constraint. Producer `pid` and consumer `input_idx` both derive from `ch_to_dst.1`, so they're consistent by construction.

## Note

`attention_layernorm_phased_3phase_pnr` fails at a **pre-existing** `phase_concat` fabric-fit check (`pb_pnr.rs:3221`, "Phase 'qkv' does not fit… PMU:36") — identical on `main` before this change, and hit before port assignment runs. Not a regression here.

🤖 Generated with [Claude Code](https://claude.com/claude-code)</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

- 2026-07-15T22:57:32Z — const-antin — merged

- 2026-07-15T22:57:32Z — const-antin — closed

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

- 2026-07-15T22:54:36Z — Konstantin Hoßfeld — committed
- 2026-07-15T22:57:32Z — const-antin — merged
- 2026-07-15T22:57:32Z — const-antin — closed

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.

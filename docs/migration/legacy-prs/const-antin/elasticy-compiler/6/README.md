# Historical pull request: const-antin/elasticy-compiler #6

<pre>Move payload operators to CU for the shared meta datapath</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy-compiler/pull/6

Author: const-antin  
State: open  
Created: 2026-09-10T05:29:55Z  
Updated: 2026-09-10T05:55:52Z  
Closed: —  
Merged: —

## Description

<pre>Route payload-transform operators to CU configurations to match the paired hardware refactor. Previously AccumRetile, row/column append and extraction were classified/emitted as MU operators. The new hardware implements AccumRetile in the CU accumulator and places append/extraction in CU, while the remaining MU descriptors configure one shared bufferless core.

## Changes

- Classify AccumRetile, RowWiseAppend, ColWiseAppend, RetileStreamify and TiledRetileStreamify as ElementWise/CU nodes.
- Move the corresponding variants from `MetaCfg` to `ComputeCfg`, update configuration collection and packed Bluespec emission, and update the legacy dynamic emitter source as well (that legacy module is disabled in the existing pass list).
- Align compute configuration tags, fragment dispatch and simulator fabric construction with the new BSV union ordering.
- Move Rust gather/extraction execution into the scalar unit; retile packing shares the scalar unit's existing accumulator state.
- Match BSV row-vector packing and full row/column extraction, with generic width-four regressions; saturate stop rank on capacity-only retile closure.
- Reject masked extraction during graph lowering and scalar reconfiguration because the CU has no mask/offset input.
- Add a real 11-node packed-codegen fixture for the paired generated BSV integration runner.
- Reject unsupported BigAccumRetile lowering explicitly instead of conflating it with simple retile packing.

## Configuration and hardware path

```mermaid
flowchart TB
    GRAPH["Rust graph operators"] --&gt; CLASS["NodeTypeVisitor / placement"]
    CLASS --&gt; META["Remaining stream operators: MU"]
    CLASS --&gt; COMPUTE["AccumRetile / row append / col append / extraction: CU"]
    META --&gt; MC["collect_meta_cfg_for_group / emit_meta_union"]
    COMPUTE --&gt; CC["collect_compute_cfg_for_group / emit_compute_union"]
    MC --&gt; LEGACY["Legacy MU descriptors"]
    LEGACY --&gt; DECODE["BSV configuration-time MetaInstruction lowering"]
    DECODE --&gt; MU["One mkUnifiedMeta: narrow state, direct payload forwarding"]
    CC --&gt; CUCFG["BSV compute configuration tags"]
    CUCFG --&gt; ACC["mkAccum: arithmetic or retile packing, same accumulator register"]
    CUCFG --&gt; ROW["mkRowWiseAppend: tensor + vector + index"]
    CUCFG --&gt; COL["mkColWiseAppend: tensor + vector + index"]
    CUCFG --&gt; EX["mkTiledRetileStreamify: extraction"]
```

Rust does not yet emit native `MetaInstruction` bundles directly or fuse graph nodes into composed instructions. Existing MU descriptors are lowered inside BSV once at configuration time. Counter, Select, Reshape and TiledReshape remain MU operations.

## Validation and limits

33 focused Rust tests pass (6 placement, 8 config collection, 12 packed codegen, 7 scalar), plus the explicitly invoked generated fixture:

```sh
cargo test --offline --lib hwsim::passes::nodetype::
cargo test --offline --lib hwsim::passes::codegen_config::tests::
cargo test --offline --lib hwsim::passes::packed_codegen::tests::
cargo test --offline --lib hwsim::elasticy::elements::scalar::tests::
```

The paired `res/test_generated_meta_cu.sh` invokes `emit_shared_meta_cu_integration_graph` explicitly with `--ignored`, compiles the complete emitted package/serializer in BSV, validates all migrated CU tags and both extraction axes, and executes generated Counter → AccumRetile configuration/routing through actual MU/CU wrappers. Payloads, metadata, IDs, stalls and End pass. It does not execute all 11 nodes concurrently or a full fabric scheduler.

The hardware regression suite now passes 38 positive tops and 8 expected-error tops plus its storage audit. All 26 remaining legacy MU operator types and all four migrated CU configuration types receive runtime stimulus. Previously missing node/mode cases are covered; the linked matrix specifies exact limits.

This is not a clean whole-suite result. The broader Rust pass suite aborts with SIGABRT; broader fabric testing has an interconnect assertion failure. Rust row/column append execution remains explicitly unsupported as before; their BSV CU implementations have runtime and II=1 tests. The older DAM prepack backend has separate existing retile/counter limitations; comprehensive cross-simulator equivalence is not claimed.

## Paired hardware and integration

Hardware PR: https://github.com/const-antin/elasticy/pull/25

- [Detailed MU/CU wiring](https://github.com/const-antin/elasticy/blob/codex/shared-meta-datapath/docs/shared-meta-wiring.md)
- [Per-node coverage matrix and gaps](https://github.com/const-antin/elasticy/blob/codex/shared-meta-datapath/docs/shared-meta-test-coverage.md)
- [Standalone before/after benchmark](https://github.com/const-antin/elasticy/blob/codex/shared-meta-datapath/docs/shared-meta-benchmark.md)

The measured standalone MU `.so` shrank 84.1%; one million Broadcast inputs simulated 1.51x faster with identical cycle counts. These predate the coverage-driven fixes and were not rerun. They are one-sample/default-O0 measurements of the checked-in hardware revisions, including old debug logging, not Rust or whole-fabric speedup claims. The hardware's 1 GHz target remains unverified.

Integrate this change with the hardware configuration migration and regenerate existing generated programs containing the moved MU tags. This PR targets the exact starting snapshot `38e8cd4` on `codex/shared-meta-base`, so its diff contains only this migration. That base contains 12 pre-existing commits beyond the published `wip/pnr-passes-and-diagnostics` tip; those are prerequisites, not changes introduced by this PR.
</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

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

- 2026-09-10T05:08:06Z — Konstantin Hoßfeld — committed
- 2026-09-10T05:30:20Z — const-antin — cross-referenced
- 2026-09-10T05:55:25Z — Konstantin Hoßfeld — committed
- 2026-09-10T15:26:58Z — const-antin — cross-referenced
- 2026-09-10T15:30:10Z — const-antin — cross-referenced

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.

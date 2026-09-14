# Portable pull request migration plan

This is the retained preparation report. Publication is complete; see [current PR mapping](pr-map.md) for URLs and final dispositions.

Prepared locally in `/private/tmp/elasticy-publication-20260914/portable-target.git` from consolidated main `aa19e8f19d5e3dbaf84acf7ad0635c5f7caf35c1`. No remote pushes, PR mutations, comments, or closures were performed by this preparation.

## Source disposition

| Source PR | Disposition | Replacement branch / base |
| --- | --- | --- |
| elasticy#26 | Already integrated: head `20e39768` is an ancestor of selected RTL `8741d0e6`; later baseline changes retained. Target#12 is also an ancestor of main. | No duplicate draft needed |
| elasticy-compiler#5 | Already integrated: head `bef42c5f` is an ancestor of selected compiler `697b85e1`; unified address code retained and reconciled. | No duplicate draft needed |
| elasticy-compiler#6 | Already integrated: head `a044895f` is an ancestor of selected compiler `697b85e1`; shared-meta/CU migration retained. | No duplicate draft needed |
| const-antin/elasticy#30 | exact historical delta; not main-ready | `migration/pr-elasticy-30` → `migration/pr-elasticy-30-base` |
| const-antin/elasticy#31 | exact historical delta; not main-ready | `migration/pr-elasticy-31` → `migration/pr-elasticy-31-base` |
| const-antin/elasticy#34 | exact historical delta; not main-ready | `migration/pr-elasticy-34` → `migration/pr-elasticy-34-base` |
| stanford-ppl/step_tl#26 | exact historical delta; not main-ready | `migration/pr-step_tl-26` → `migration/pr-step_tl-26-base` |
| const-antin/elasticy#28, const-antin/elasticy-compiler#10 | exact historical deltas; not main-ready | `migration/pr-ragged-memory` → `migration/pr-ragged-memory-base` |
| const-antin/elasticy#29, const-antin/elasticy-compiler#11 | main-based draft; focused compiler and BSV integration passed | `migration/pr-unary-sequences` → `main` |

## Branch construction and review limits

The five historical-base drafts deliberately compare against dedicated translated-base branches, not main. Each base uses the consolidated main root tree with the relevant source component replaced by its actual PR merge-base snapshot; each head contains the exact original source head subtree. Tree hashes were checked for equality. Source commits remain unchanged and reachable through merge parents. These bases and drafts must not be merged into main as a shortcut: they would replace verified components with historical versions.

The unary draft is different: each original source commit was applied under its monorepo prefix onto main, followed by target#17 root integration commits with obsolete gitlink edits removed. Original author names, emails and dates were preserved, and original commits remain reachable as merge parents. All three verified PMU blobs remain exactly unchanged.

Ragged can be grouped faithfully: target#16 pins RTL `f71ce58a` and compiler `b33c5c5b`, exactly the current source PR heads. Its replacement combines both source snapshots and all target#16 root documentation/probes/graph exports, excluding only obsolete first-party gitlink edits. Source trees are exact; 61 files differ from the translated base.

## Conflicts that still require engineering before main integration

- **Ragged (RTL#28/compiler#10):** real-file metadata replaces parts of `Configs.bsv`, `AddressStream.bsv`, compiler `bsv_address_stream.rs`, `packed_codegen.rs`, and generated fixture contents. A future main port must retain IndexedPulse trigger boundaries, explicit scalar_metadata, the verified PMU implementation, and regenerate all affected packed configs. The late-data-End completion fix is already provided by the verified PMU overlay; the source PR adds a regression but does not modify PMU source in its net diff.
- **Throughput (RTL#30):** `AddressStream.bsv` conflicts with reconciled IndexedPulse/scalar_metadata code. Its patch also edits `AddressStreamIndexedPulseTest.bsv`, absent from main; the historical draft preserves that prerequisite test from its source base. Pipeline/prefetch/cancel changes remain pending.
- **Virtual accumulation (RTL#31):** `BSV_PMU.bsv` conflicts with the selected verified implementation. PMUTypes delta and tests are preserved in the draft. This feature remains explicitly excluded from main.
- **Accumulator residency (RTL#34):** `BSV_PMU.bsv` conflicts with the selected verified implementation. Remote-terminal publication is already covered by verified `f9857d55` using `writeNextKind` over split banks; source#34 uses direct `mem_nk.upd` on its older base. Its accumulator workspace residency/reclamation changes are not integrated and must not overwrite verified behavior.
- **Frontend#26:** net patch changes `src/sim/__init__.py` across later ownership/serialization work. Its source-specific step_perf_ir and step-perf gitlink changes are preserved exactly on the translated historical base. Main remains exactly the selected `e7ebd6aa` frontend.

## Existing target PRs

Do not overwrite target branches or force-push their histories. Publish the new prepared drafts and link target#16/#17 as prior integration discussions. Target#12, #11, and #10 heads are already ancestors of main; closing them as incorporated can be considered separately. Target#8 is not an ancestor and was not modified or silently classified as integrated.

## Local references

### migration/pr-elasticy-30
- Head: `f4aa540066522d82852416fdab12ab15d1fb7c2c`
- Base: `cae021a1c06d95e0ea2543beb19ac1b77baa00b1` (`migration/pr-elasticy-30-base`)
- Patch: `/private/tmp/elasticy-publication-20260914/migration--pr-elasticy-30.patch`
- Original → translated commit mapping:
  - `31b639a8a8a1abc9e4e683b1309f6c6cb6b6519d` → `f4aa540066522d82852416fdab12ab15d1fb7c2c`
  - `9cf5d77993cb1a657c087008894be8155353cea8` → `cae021a1c06d95e0ea2543beb19ac1b77baa00b1`

### migration/pr-elasticy-31
- Head: `b0ecc8f9a39f09678ae82a9499a39b1e030a7746`
- Base: `854c92a48f4db56439de523f8d6e1b88b07d7801` (`migration/pr-elasticy-31-base`)
- Patch: `/private/tmp/elasticy-publication-20260914/migration--pr-elasticy-31.patch`
- Original → translated commit mapping:
  - `0473b6070cff2ad257179328dc522f8de7e5ecdb` → `b0ecc8f9a39f09678ae82a9499a39b1e030a7746`
  - `9cf5d77993cb1a657c087008894be8155353cea8` → `854c92a48f4db56439de523f8d6e1b88b07d7801`

### migration/pr-elasticy-34
- Head: `a6084d248e26d550d4b55f1f4090c80919a86d8a`
- Base: `b029f0081e3266139d1abb3d48c67a5bed0242d5` (`migration/pr-elasticy-34-base`)
- Patch: `/private/tmp/elasticy-publication-20260914/migration--pr-elasticy-34.patch`
- Original → translated commit mapping:
  - `60d2d0d6b48364716208293f619cc3cc05689f96` → `a6084d248e26d550d4b55f1f4090c80919a86d8a`
  - `61e28dbeda448bf469ba5959d42e9cf27cd75374` → `b029f0081e3266139d1abb3d48c67a5bed0242d5`

### migration/pr-step_tl-26
- Head: `78e6a0ba0bf0c80453df8fb44674cf47e3020558`
- Base: `c43e9118831e925088e35f78f87f290287d2b9cb` (`migration/pr-step_tl-26-base`)
- Patch: `/private/tmp/elasticy-publication-20260914/migration--pr-step_tl-26.patch`
- Original → translated commit mapping:
  - `fc349e0804834265476afe0572ec136d842ad4c8` → `78e6a0ba0bf0c80453df8fb44674cf47e3020558`
  - `de47b9ff6060bd4f028fe05927e052ae17fc41d9` → `c43e9118831e925088e35f78f87f290287d2b9cb`

### migration/pr-ragged-memory
- Head: `1c56e0081d5274aa79e5914de3d805b0135f71ba`
- Base: `ed5a55e5e36d7ec0e0797d90bc3de4f21b1628c9` (`migration/pr-ragged-memory-base`)
- Patch: `/private/tmp/elasticy-publication-20260914/migration--pr-ragged-memory.patch`
- Original → translated commit mapping:
  - `f71ce58af695f3669caeb2888a245fa2fb4771d7` → `1c56e0081d5274aa79e5914de3d805b0135f71ba`
  - `b33c5c5ba89176451079fa98c718223a2c558f5d` → `1c56e0081d5274aa79e5914de3d805b0135f71ba`
  - `0a10881ba769d6f55e18546e94fe0fc85327f0a5` → `1c56e0081d5274aa79e5914de3d805b0135f71ba`

### migration/pr-unary-sequences
- Head: `c596fbf741c155fd511044e9d733fdcbdb2ecfab`
- Base: `aa19e8f19d5e3dbaf84acf7ad0635c5f7caf35c1` (`main`)
- Patch: `/private/tmp/elasticy-publication-20260914/migration--pr-unary-sequences.patch`
- Original → translated commit mapping:
  - `0f2bf9c8680384205a407c6ad5f8c1f56840c674` → `44233e39a7f18725b849e1311361ee9902a2dd33`
  - `43894a77e6cfa1cf7e3b0665a5fd01f05eb574f3` → `7ad82880a6148fd733cabd69072a3c17bc27dd73`
  - `59cdc9ef7edb44b27a609db985a327c3d91d4e2c` → `4fb679fe5f16848153a5874338ba669dc7556de0`
  - `325aa711696853da7a51c2c23af1e75c4ce390d4` → `f7ef3940cdae0b40f86daeabfeec7b95692da1fe`
  - `d5161e9c792c9bb50384528c40c427694e50d23e` → `c596fbf741c155fd511044e9d733fdcbdb2ecfab`

## Validation

- `git diff --check BASE HEAD` passed for all six prepared drafts.
- Historical component base/head tree hashes exactly match the source PR merge-base/head trees.
- Unary source authors/dates match original commits; verified PMU blobs are unchanged.
- Source patches and per-file forward/reverse applicability reports: `{owner__repo}/portable-analysis/NUMBER/` and `portable-pr-analysis.json`.
- Original source refs: `refs/archive/source/COMPONENT/pr-N` and `refs/archive/source/COMPONENT/pr-N-base` in the local bare repository.
- Unary integration passed: 41 distinct library tests (one existing opt-in fixture ignored), two Python validator tests, BSV length limits 5/3, invalid/zero-length rejection, CU routing, actual generated Taylor execution, and oversized-codegen rejection. Log: `unary-integration-validation.log`.
- The full existing `scripts/test_unary_sequences.sh` passed in an isolated checkout. No inherited historical benchmark result is presented as fresh validation; no new full production workload benchmark was run.

The source API inventory contains **52 PRs** (13 RTL, 10 compiler, 29 frontend), including 41 closed and 11 open. JSON archive export is complete; archive formatting/publication is handled separately.

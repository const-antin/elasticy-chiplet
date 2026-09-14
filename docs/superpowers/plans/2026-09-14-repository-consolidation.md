# Repository Consolidation Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans to implement this plan task by task. This document plans the migration; it does not authorize publishing comments or closing PRs.

**Goal:** Consolidate first-party code and active work into `const-antin/elasticy-integrated`, preserve Git history and transferable conversations, and retain original PR reviews in archived source repositories.

**Architecture:** Replace the three first-party submodules with ordinary directories at their existing paths. Import original Git histories without squashing or rewriting them, then port outstanding PR changes relative to their actual bases. Keep source repositories as historical archives.

**Tech Stack:** Git, GitHub CLI/API, Python, Rust, Bluespec, Git-backed wikis.

**Spec:** The user's accepted migration approach in this conversation: preserve historical PRs in source repositories; move unfinished work into target PRs with links and attribution. This plan adds repository-specific execution details.

## Global constraints

### User-selected sources (supersede provisional baseline selection below)

- Parent baseline: `codex/dam-backend-integration` at `b619c3933d7944433ee178c1892493cbdcba46c2`.
- Elasticy general baseline: `codex/dam-bluesim-backend` at `8741d0e6e042866235c2b4a23b541d7a32d86f0a`.
- Elasticy PMU and memory-system authority: `732ef6b3f09342104af4b415b3179a07c4dacb37`, including the remote-chain fix. Do not import conflicting PMU/memory behavior from the DAM baseline.
- Hwsim general baseline: `wip/pnr-passes-and-diagnostics` at `697b85e106cbf7c2ea74135458497ffc65e1fbe9`.
- Hwsim verified PMU/compiler authority: `4986d7d71f24643818e61a2ff551d93ce7bb038f`, resolved and fetched from the renamed `const-antin/elasticy-compiler` repository.
- Frontend baseline: `e7ebd6aa0383baa2658b979b77c17302ec0d1685`. Do not silently use the current frontend gitlink instead.
- Reconcile at the behavior/hunk level where PMU and DAM code share files. Inventory allocator, memory routing/protocols, instruction encoding, metadata, configuration generation, and corresponding tests; filenames containing PMU alone are insufficient.
- Produce a source-provenance map and verify PMU/remote-chain behavior and the retained DAM backend independently, then together.
- Execute locally in `.worktrees/repository-consolidation` on `codex/repository-consolidation`. Publishing, live issue/discussion transfers, remote PR changes, and archival remain deferred. GitHub-hosted metadata cannot actually be transferred through a local worktree.

- Preserve `elasticy/`, `hwsim/`, and `step_tl/` paths.
- Preserve the existing dirty workspace. Execute in a separate clone; never reset or clean the current checkout.
- Do not squash or rewrite imported source history. Ported commits may need new IDs; retain author and author date when replaying them.
- Do not assume any repository's `main` contains the active integration baseline.
- Do not merge unfinished features as part of the structural migration.
- Keep `elasticy_fpga` and third-party dependencies outside the first-party consolidation.
- Do not delete source repositories or force-push existing branches.
- Native transfers retain original conversations; recreated PRs have new PR metadata and require fresh CI/review.
- Recheck repository ownership, PR states, and branch tips immediately before execution.

## Observed state on 2026-09-14

Target: `const-antin/elasticy-integrated`, default branch `main`; local branch `codex/dam-backend-integration`. Target Wiki and Discussions are enabled. The workspace contains tracked and untracked changes, including component changes.

| Component | Resolved GitHub repository | Current target HEAD gitlink |
|---|---|---|
| elasticy | const-antin/elasticy | 8741d0e6e042866235c2b4a23b541d7a32d86f0a |
| hwsim | const-antin/elasticy-compiler | 697b85e106cbf7c2ea74135458497ffc65e1fbe9 |
| step_tl | stanford-ppl/step_tl | 4614fe4a130b0ca7c8486200838a867f6252a03b |

These pins describe the current local integration branch, not a decision to use them for `main`. `const-antin/step_tl` did not resolve; the old URL still resolved to `stanford-ppl/step_tl`. Resolve that ownership discrepancy before its issue/discussion transfers.

### Open PR inventory and provisional routing

| Source PR | Actual base | Proposed handling |
|---|---|---|
| elasticy #26: optimized DAM models | codex/shared-meta-datapath | Inspect pairing with integrated #12; combine component changes into that existing integration effort if confirmed. |
| elasticy #28: ragged metadata | codex/dam-bluesim-backend | Inspect pairing with integrated #16. |
| elasticy #29: unary sequences | codex/dam-bluesim-backend | Inspect pairing with integrated #17. |
| elasticy #30: reader/writer throughput | codex/dam-bluesim-backend | Dedicated replacement unless dependency analysis proves it belongs to another PR. |
| elasticy #31: PMU virtual pages | codex/dam-bluesim-backend | Dedicated replacement; inspect overlap with #34 before ordering. |
| elasticy #34: PMU remote storage | main | Dedicated replacement based on a compatible monorepo baseline. |
| step_tl #26: FlashDecode Scan, draft | working/fa-decode | Draft replacement; map dependencies on target FlashDecode work. |

`hwsim` has zero open PRs. Target has six open PRs: #8, #10, #11 (draft), #12, #16, #17. Preserve these PR objects where feasible; #8/#10/#11 require migration compatibility work even without an obvious component pairing. Pairings above are inferred from titles and branch names, not verified from patches.

## Task 1: Capture inventory and recovery material

**Outputs:** A local backup directory outside the repository; later commit only a sanitized migration manifest at `docs/migration/repository-map.json` and PR mapping at `docs/migration/pr-map.md`.

- [ ] Mirror-clone each source and target; separately fetch PR head refs and any required local-only commits into backup refs. Verify bundles with `git bundle verify`. Download LFS objects where present.
- [ ] Save tracked binary diffs and inventory untracked files for the parent and each component. Store any selected untracked-file backup privately; never commit keys, credentials, logs, or generated artifacts as migration content.
- [ ] Export paginated issue, PR, review, review-comment, discussion, category, label, milestone, release, and repository-setting inventories. Clone every available wiki separately. Record inaccessible or unavailable data explicitly.
- [ ] Record repo identity, visibility, exact branch tips, component pins per active target branch, nested gitlinks, and all seven PR head/base SHAs. Inventory commit ranges and changed paths for the six existing target PRs as well.
- [ ] Resolve `step_tl` ownership. Code and PR analysis can continue independently; issue/discussion transfer waits for compatible ownership and visibility.

**Acceptance:** Every active PR has a recoverable head and base; the manifest distinguishes remote state from local WIP. Backups are outside Git-tracked content.

## Task 2: Establish monorepo baselines without changing behavior

**Files:** `.gitmodules`, `Makefile`, `scripts/bootstrap.sh`, `README.md`; the three component directories; any scripts identified as relying on component-local Git roots.

- [ ] In an isolated clone, choose the target branch to consolidate first by inspecting the existing integration PR dependency graph. Record the decision and its pins in the manifest. Apply the same conversion separately to other live bases as needed; do not force all work onto `main`.
- [ ] For each component, fetch the exact pinned commit and retain source branches/tags under collision-free names such as `legacy/elasticy/<name>`. Bring its original history into ancestry and its tree into the existing directory using a non-squashed subtree-style import.
- [ ] Replace only the first-party gitlink entries with tracked directories. Preserve original commit IDs in imported ancestry. Confirm author and date metadata on sampled historical commits.
- [ ] Lift retained nested-submodule declarations into the root `.gitmodules` using full paths such as `elasticy/bsc-contrib`, `hwsim/step_perf_ir`, and `step_tl/step_perf_ir`. Inventory and resolve the documented dangling hwsim gitlink before attempting recursive initialization. Keep distinct dependency pins where they differ.
- [ ] Update bootstrap and Make targets to initialize retained dependencies. Remove first-party `submodule update --remote` behavior. Search for `git -C`, component `.git` assumptions, and submodule commands in build/CI scripts and repair migration-related assumptions only.
- [ ] Compare each imported tracked file against its pinned source tree; document only intended metadata/bootstrap differences. Confirm the imported commit is an ancestor with `git merge-base --is-ancestor`.
- [ ] Validate in a fresh clone, including retained dependencies. Run `make doctor`, `make step-tl-proto`, the existing applicable Python tests, `cargo test -p hwsim` from `hwsim`, and an existing tiny end-to-end flow on a machine with the required toolchain. Record missing tools and baseline failures rather than claiming a full pass.

**Acceptance:** Same component content and behavior at each selected baseline, original history reachable, and fresh-clone setup succeeds. Open the structural migration PR separately from feature ports when execution is authorized.

## Task 3: Port unfinished PRs in dependency order

**Files:** Existing component paths changed by each original PR; `docs/migration/pr-map.md`.

- [ ] For each source PR, compute its merge base against its recorded base branch. Determine which prerequisites and patches already exist in the chosen target baseline; use ancestry and patch/content comparison, not branch names alone.
- [ ] Confirm or reject the provisional #26/#12, #28/#16, and #29/#17 pairings by inspecting diffs and component pins. Record one destination per source PR. Prefer updating the existing integration PR when its branch can be adapted through normal commits without corrupting its intended diff.
- [ ] Choose the nearest compatible monorepo base for each PR. If a necessary dependency remains unmerged, create an explicit stacked PR or migrate its development base first. Do not cherry-pick an entire branch against `main` and accidentally include unrelated work.
- [ ] Port only the intended delta into `elasticy/` or `step_tl/`. Replay commits with path relocation where appropriate, preserving author/author date; handle merge commits deliberately. Record original and new commit IDs. Avoid a blanket cherry-pick because original source paths were repository-relative.
- [ ] Inspect the resulting target diff for deletions, duplicate imports, unrelated baseline changes, and residual first-party gitlinks. Run each PR's existing regression tests plus affected integration checks. Establish before/after baseline failures when needed.
- [ ] Prepare the destination PR description with the source URL, original author, source base/head SHAs, dependency PRs, porting adjustments, unresolved review points, and validation. Preserve draft status for step_tl #26.
- [ ] Re-run CI and request new review when authorized. Historical approvals remain evidence at the original URL; do not treat them as target approvals.
- [ ] After the target branch is pushed and its diff verified, record the destination URL. With explicit authorization to post migration messages, add reciprocal links and close the old PR as superseded, never as merged unless it actually was merged there.

**Acceptance:** Each of the seven source PRs is accounted for as already incorporated, deliberately completed in the source, or mapped to exactly one active target effort. Existing target PRs remain coherent and contain their required component changes.

## Task 4: Move conversations and documentation

**Files:** `docs/migration/repository-map.json`, target wiki Git repository, migration log outside Git for raw metadata.

- [ ] Prepare compatible labels, milestones, and discussion categories. Check visibility constraints before each transfer.
- [ ] Transfer a representative issue and eligible discussion first; compare original author, creation date, comments/replies, reactions, and applicable answer/state metadata against the export. Record discrepancies before bulk transfers.
- [ ] Transfer remaining eligible conversations in resumable batches with source IDs and destination URLs recorded. Handle announcement discussions through a verified recategorization route if possible; otherwise preserve and link the originals. For closed issues, test current transfer support; do not silently reopen/reclose them because that changes historical closure metadata.
- [ ] Merge wiki histories, resolve page/attachment collisions with component-prefixed names, and fix links and shared Home/sidebar/footer pages. Inspect rendered target pages and representative older revisions.
- [ ] Copy required releases/assets with namespaced tags, documenting changed release metadata. Reconfigure repository settings and automation separately; retain history that has no native transfer in source archives.

**Acceptance:** Counts and source-to-destination mappings reconcile; every exception has an explicit retained location. Do not describe copied records as preserving native metadata if they do not.

## Task 5: Verify cutover and archive sources

- [ ] Re-fetch branch tips and re-list open PRs/issues to catch changes since inventory. Port late changes and repeat only affected validation.
- [ ] Verify that every active target branch needed for ongoing work uses the intended integrated component content, and no new work depends on an unrecorded local-only commit.
- [ ] Verify issue/discussion links, wiki links, release downloads, access settings, CI, and clean-clone build/setup. Retain machine-readable mappings and a readable migration index.
- [ ] When publication is authorized, update source README/descriptions to direct new work to `const-antin/elasticy-integrated`, then archive source repositories after active PR handoffs are complete. Do not delete them.

**Acceptance:** Target is the active development location. Original PR reviews, authorship, timestamps, and non-transferable metadata remain accessible in source archives.

## Recovery and stopping rules

- Before publication, discard only the isolated migration checkout and retry from recorded refs; the user's working checkout remains untouched.
- If a component tree or PR diff cannot be reconciled, stop that port and keep its source PR active; other independent inventory work can continue.
- If a native transfer loses unexpected metadata, stop further transfers and investigate using the exported record. Git reverts do not undo GitHub transfers.
- After publication, correct code through ordinary commits/reverts. Unarchive a source if work must resume there. Reverse transfers, when supported, are separate operations and may create further metadata events; do not promise exact rollback.

## Reference documentation

- [Issue transfers](https://docs.github.com/en/issues/tracking-your-work-with-issues/administering-issues/transferring-an-issue-to-another-repository)
- [Discussion transfers and announcement restriction](https://docs.github.com/en/discussions/managing-discussions-for-your-community/managing-discussions)
- [Fetching PR changes](https://docs.github.com/en/pull-requests/how-tos/review-pull-requests/checking-out-pull-requests-locally)
- [Wiki Git access](https://docs.github.com/en/communities/documenting-your-project-with-wikis/adding-or-editing-wiki-pages)
- [Repository archival](https://docs.github.com/en/repositories/archiving-a-github-repository/archiving-repositories)

# Single Payload Tag Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remove the legacy duplicate payload tag, carry all payload beats as `Tag_Data`, restore `s44` data output, and recompile the full system.

**Architecture:** `ChannelMessageBody` has one payload-bearing stream variant. The PMU, its wrapper, metadata/compute stages, group ingress, and group egress all consume and emit `Tag_Data`; standalone `Tag_EndToken` behavior is unchanged.

**Tech Stack:** Bluespec SystemVerilog, GNU Make, Bluesim, Git.

**Spec:** `docs/superpowers/specs/2026-09-03-remove-tag-inner-design.md`

## Global Constraints

- Remove every tracked legacy-tag reference; do not add a compatibility alias.
- Preserve standalone `Tag_EndToken` ordering and acknowledgement behavior.
- Preserve unrelated existing worktree changes.

---

### Task 1: Capture the Existing Regression

**Files:**
- Read: `tmp.txt`
- Read: `tmp.html`
- Test: existing `mkModernHeteroSystemTest` Bluesim trace

**Interfaces:**
- Consumes: `ChannelMessage { body: Tag_Data | Tag_EndToken, id: GlobalPortID }`
- Produces: trace traffic from PMU stream `s44` to destination input `s72.p1`

- [ ] **Step 1: Verify the existing trace fails**

Run `rg -n '"sid": 44|"sid": 72|data:0 end:1|id:    72.*Tag_EndToken' tmp.html tmp.txt`.

Expected: `s44` has 16 data beats on each input while `s72.p1` reports `data:0 end:1`.

- [ ] **Step 2: Verify the source invariant fails**

Run a repository-wide search for the removed legacy payload-tag name.

Expected: tracked matches exist in the type, PMU path, tests, and documentation.

### Task 2: Collapse the Protocol to `Tag_Data`

**Files:**
- Modify: `src/Types.bsv`
- Modify: `src/SCU/Groups/Reconfigurable_PMU_3META_COMPUTE.bsv`
- Modify: `src/SCU/elements/ReconfigurableMemoryUnit.bsv`
- Modify: `src/SMU/BSV_PMU.bsv`
- Modify: `test/PMUParallelB2LShape8x2Test.bsv`
- Modify: `test/PMUPassthroughStreamTest.bsv`
- Modify: `test/PMUReleaseOnEndTokenTest.bsv`
- Modify: `.cursor/rules/readme-hierarchy.mdc`
- Modify: `docs/superpowers/plans/2026-08-11-decentralized-group-scheduler-phase1.md`

**Interfaces:**
- Consumes: existing `Tag_Data Tuple3#(Data, StopToken, TileSt)`
- Produces: `ChannelMessageBody` with one payload tag; PMU APIs accept and return `Tag_Data`

- [ ] **Step 1: Remove the duplicate union arm**

Delete the duplicate payload arm from `ChannelMessageBody` and update its nearby protocol comment.

- [ ] **Step 2: Migrate PMU production and consumption**

Replace every legacy-tag constructor, pattern, and projection in `BSV_PMU.bsv`, `ReconfigurableMemoryUnit.bsv`, and the focused PMU tests with `Tag_Data`. Preserve tuple fields and end-token branches.

- [ ] **Step 3: Remove PMU group tag translation**

In `Reconfigurable_PMU_3META_COMPUTE.bsv`, enqueue ingress as `Tag_Data`. Match `Tag_Data` in both `attach_out` and `accept_deq`, leaving valid same-SID beats for the output handshake to dequeue.

- [ ] **Step 4: Remove documentation references**

Replace tracked documentation/rule references with `Tag_Data`, adjusting prose that described an inner/outer distinction.

- [ ] **Step 5: Verify the invariant**

Run a repository-wide search for the removed legacy payload-tag name.

Expected: exit status 1 with no output.

- [ ] **Step 6: Compile and run focused tests**

Run:

```bash
make TOPFILE=test/PMUReleaseOnEndTokenTest.bsv TOPMODULE=mkPMUReleaseOnEndTokenTest b_all
make TOPFILE=test/PMUPassthroughStreamTest.bsv TOPMODULE=mkPMUPassthroughStreamTest b_all
make TOPFILE=test/PMUParallelB2LShape8x2Test.bsv TOPMODULE=mkPMUParallelB2LShape8x2Test b_all
```

Expected: all compile and pass.

### Task 3: Verify the Full-System Regression

**Files:**
- Compile: `src/System/ModernHeteroSystem.bsv`
- Verify: regenerated Bluesim output

**Interfaces:**
- Consumes: current `instructions.hex` and workload fixture
- Produces: `build/bin/mkModernHeteroSystemTest_b_sim`

- [ ] **Step 1: Recompile the requested system**

Run `make lightning TOPFILE=src/System/ModernHeteroSystem.bsv TOPMODULE=mkModernHeteroSystemTest b_compile`.

Expected: Bluespec compilation and Bluesim linking succeed.

- [ ] **Step 2: Run Bluesim and capture a fresh trace**

Run `DYLD_INSERT_LIBRARIES=./dpi/stackfix.dylib LD_LIBRARY_PATH=. build/bin/mkModernHeteroSystemTest_b_sim`.

Expected: the run emits `Tag_Data` on `s44 -> s72.p1` before its `Tag_EndToken`.

- [ ] **Step 3: Inspect the final diff**

Run `git diff --check`, inspect the scoped diff, and confirm unrelated worktree changes remain untouched.

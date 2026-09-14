# Shared Meta Datapath Implementation Plan

> **For agentic workers:** Use superpowers:subagent-driven-development. Execute in the existing paired worktrees; do not merge or publish.

**Goal:** One composable meta control datapath with no tile-sized internal state, plus CU migration of payload transforms.

**Architecture:** Route payloads directly from upstream FIFOs. Store only narrow control state. Counter and Select/Reshape constant generation remain combinational in the MU. AccumRetile shares the CU accumulator; append and extraction operators use the CU.

**Tech Stack:** Bluespec, Bluesim, Rust hwsim.

**Spec:** ../specs/2026-09-09-shared-meta-datapath-design.md (user's subsequent zero-payload-state constraints take precedence).

## Global Constraints

- II=1 whenever semantics and input/output availability permit.
- No MU Tile, Data or ChannelMessage registers/FIFOs, including pipeline registers.
- Preserve independent st/t_st, references, IDs, End and partial acknowledgements.
- Approximately 1 GHz architectural target; no timing-closure claim without a flow.
- Counter, Select, Reshape and TiledReshape remain MU operations.
- AccumRetile, RowWiseAppend, ColWiseAppend and payload extraction move to CU.

## Tasks

- [x] CU BSV migration: move configuration tags and port decoding; fold AccumRetile into mkAccum's register; move append/extraction interfaces; remove production meta instances; verify direct and wrapper tests.
- [x] hwsim migration: node classification, compute/meta collectors, both Bluespec emitters and rustsim compatibility; placement and emitted-config tests.
- [x] Bufferless parallelizer reference implementation: direct forwarding, narrow recurrence and terminal recipient masks; verify per-lane traces, backpressure and II=1.
- [x] Shared MU primitive ISA and datapath: define narrow state and composable controls, lower remaining operators and replace wrapper fanout/mux/ack chains.
- [x] Validation and review: 23 focused Bluesim tops compile/link/run with token-trace and throughput assertions; 28 targeted Rust placement/configuration/emitter/simulation tests pass; native-config validation and no-payload-state structural audit pass; diagram and instruction documentation updated. Full generated-program regeneration and ASIC timing closure are outside this validation.

## Progress

- Paired worktrees created. Baseline TakeLast wrapper test is stale (tuple4 vs tuple3).
- Rust placement test changed to demand CU placement; initial offline build failed dependency resolution, then retried with existing checkout's Cargo.lock.
- Production MU now instantiates one shared core; migrated CU and hwsim changes are implemented.
- Final focused regressions and source review complete. The broad Rust pass suite aborts with SIGABRT; broad fabric tests retain an interconnect assertion failure. See ../../shared-meta-datapath.md for validation details.

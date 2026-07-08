# Automatic DAG-scheduled phase placement — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Automatically derive a valid phase order from a step program's own color (context) dependency DAG — instead of requiring a hand-written `phases` list — and place it onto the real, fixed `default_fabric()` by reusing the existing phased-placement pipeline unmodified.

**Architecture:** A new pure, unit-testable `topological_color_order` (Kahn's algorithm with deterministic tie-breaking) sorts a color dependency graph. A new `derive_topological_phases` builds that graph from the same signal `run_phased_placement_with_options` already computes internally (`detect_cross_context_blocking` over packed groups), then calls `topological_color_order`. A thin `run_dag_scheduled_placement` wrapper feeds the derived phase list into the existing, **unmodified** `run_phased_placement_with_options` — which already targets `default_fabric()` and already produces the phase/fabric visualization via `write_phase_graph_html`, so both come for free.

**Tech Stack:** Rust, existing `hwsim` crate passes (`placer`, `packed_packing`) and the phased-placement machinery already in `hwsim/src/pb_pnr.rs`.

## Global Constraints

- Spec: `hwsim/docs/superpowers/specs/2026-07-08-dag-scheduled-phase-placement-design.md`.
- One phase per color (not grouped) — each color/context becomes its own phase.
- DAG edges = cross-color data dependency, the same signal `placer::detect_cross_context_blocking` already computes (color A → color B iff some group in A feeds a group in B).
- Any valid topological order is acceptable — no search for a demand-minimizing order. Ties among simultaneously-ready colors must be broken deterministically (ascending color id), for reproducibility.
- Target fabric is `placer::default_fabric()` (10×9) — this is already hardcoded inside `run_phased_placement_with_options`; do not add a fabric parameter or change it.
- `run_phased_placement_with_options` must not be modified, and none of its 5+ existing callers may be touched.
- Fail loudly on both failure modes: a color-dependency cycle (not an actual DAG) panics with a diagnostic naming the stuck colors and an example edge; a placement that doesn't fit `default_fabric()` relies on `run_phased_placement_with_options`'s own existing panics/asserts — no new fit-checking logic is added.
- Test target: `examples/full_decode_stitched/tile_d_32/full_decoder_tile_d_32.pb` (lives in `elasticy-rebuttal/examples/`, **one level above** `hwsim/` — reference it as `"../examples/full_decode_stitched/tile_d_32/full_decoder_tile_d_32.pb"`, confirmed via a direct `std::env::current_dir()` check during `cargo test` that the crate root, `hwsim/`, is always the runtime cwd regardless of which source file the test lives in).

All file paths below are relative to `/Users/konstantinhossfeld/git/kunle/elasticy-rebuttal/hwsim`.

---

### Task 1: `topological_color_order` — pure Kahn's-algorithm sort with unit tests

**Files:**
- Modify: `src/pb_pnr.rs` (insert before the doc comment for `run_phased_placement`)
- Test: same file (this module is one big `#[cfg(test)] mod test { ... }`, so new `#[test] fn`s live alongside the new function, no separate test file)

**Interfaces:**
- Produces: `fn topological_color_order(all_colors: &HashSet<usize>, color_edges: &HashMap<usize, HashSet<usize>>) -> Vec<usize>` — panics with a message containing the substring `"do not form a DAG"` if `color_edges` isn't acyclic.

- [ ] **Step 1: Find the exact insertion point**

Run: `grep -n "Run per-phase placement: group protobuf contexts into phases" src/pb_pnr.rs`

Expected: one match — this is the doc comment immediately preceding `fn run_phased_placement`. If the surrounding text has changed since this plan was written, locate `fn run_phased_placement(` directly (`grep -n "fn run_phased_placement("`) and insert immediately before its doc comment instead.

- [ ] **Step 2: Write the failing tests**

Find this exact text in `src/pb_pnr.rs`:

```rust
    /// Run per-phase placement: group protobuf contexts into phases,
    /// then place each phase independently on the given fabric.
```

Replace it with (this inserts the new tests *and* leaves the original doc comment + `fn run_phased_placement` untouched immediately after):

```rust
    #[test]
    fn topological_color_order_sorts_a_simple_chain() {
        let all_colors: HashSet<usize> = [0usize, 1, 2].into_iter().collect();
        let color_edges: HashMap<usize, HashSet<usize>> = [
            (0usize, [1usize].into_iter().collect()),
            (1usize, [2usize].into_iter().collect()),
        ].into_iter().collect();

        assert_eq!(topological_color_order(&all_colors, &color_edges), vec![0, 1, 2]);
    }

    #[test]
    fn topological_color_order_is_deterministic_for_a_diamond() {
        // 0 -> 1, 0 -> 2, 1 -> 3, 2 -> 3: both 1 and 2 become ready at the
        // same time after 0 is placed; the smaller id (1) must come first.
        let all_colors: HashSet<usize> = [0usize, 1, 2, 3].into_iter().collect();
        let color_edges: HashMap<usize, HashSet<usize>> = [
            (0usize, [1usize, 2].into_iter().collect()),
            (1usize, [3usize].into_iter().collect()),
            (2usize, [3usize].into_iter().collect()),
        ].into_iter().collect();

        assert_eq!(topological_color_order(&all_colors, &color_edges), vec![0, 1, 2, 3]);
    }

    #[test]
    fn topological_color_order_includes_isolated_colors() {
        // Color 5 has no edges at all; it must still appear in the output.
        let all_colors: HashSet<usize> = [0usize, 1, 5].into_iter().collect();
        let color_edges: HashMap<usize, HashSet<usize>> = [
            (0usize, [1usize].into_iter().collect()),
        ].into_iter().collect();

        let order = topological_color_order(&all_colors, &color_edges);
        assert_eq!(order.len(), 3);
        assert!(order.contains(&5));
        // 0 must still come before 1.
        assert!(order.iter().position(|&c| c == 0) < order.iter().position(|&c| c == 1));
    }

    #[test]
    #[should_panic(expected = "do not form a DAG")]
    fn topological_color_order_panics_on_cycle() {
        let all_colors: HashSet<usize> = [0usize, 1].into_iter().collect();
        let color_edges: HashMap<usize, HashSet<usize>> = [
            (0usize, [1usize].into_iter().collect()),
            (1usize, [0usize].into_iter().collect()),
        ].into_iter().collect();

        topological_color_order(&all_colors, &color_edges);
    }

    /// Run per-phase placement: group protobuf contexts into phases,
    /// then place each phase independently on the given fabric.
```

- [ ] **Step 3: Run the tests to verify they fail (function doesn't exist yet)**

Run: `cargo build --lib -p hwsim 2>&1 | grep "cannot find function"`
Expected: `error[E0425]: cannot find function `topological_color_order` in this scope` (repeated for each call site) — confirms the tests are wired up and currently fail to compile because the function doesn't exist.

- [ ] **Step 4: Implement `topological_color_order`**

Find this exact text (the same anchor from Step 2, now with the tests already inserted before it):

```rust
    #[test]
    fn topological_color_order_sorts_a_simple_chain() {
```

Insert immediately before it:

```rust
    /// Topologically sort a directed graph of "colors" (contexts) using
    /// Kahn's algorithm, breaking ties among simultaneously-ready colors by
    /// ascending color id so the result is deterministic — a DAG generally
    /// has many valid linear extensions, and non-deterministic output would
    /// be a bad property for a research artifact.
    ///
    /// Panics if `color_edges` isn't actually acyclic (some colors never
    /// become ready), naming the stuck colors and one example edge between
    /// them.
    fn topological_color_order(
        all_colors: &HashSet<usize>,
        color_edges: &HashMap<usize, HashSet<usize>>,
    ) -> Vec<usize> {
        use std::collections::BTreeSet;

        let mut in_degree: HashMap<usize, usize> = all_colors.iter().map(|&c| (c, 0)).collect();
        for dsts in color_edges.values() {
            for &dst in dsts {
                *in_degree.entry(dst).or_insert(0) += 1;
            }
        }

        let mut ready: BTreeSet<usize> = in_degree.iter()
            .filter(|(_, &deg)| deg == 0)
            .map(|(&c, _)| c)
            .collect();

        let mut order: Vec<usize> = Vec::new();
        while let Some(&color) = ready.iter().next() {
            ready.remove(&color);
            order.push(color);
            if let Some(dsts) = color_edges.get(&color) {
                let mut sorted_dsts: Vec<usize> = dsts.iter().copied().collect();
                sorted_dsts.sort_unstable();
                for dst in sorted_dsts {
                    let deg = in_degree.get_mut(&dst).expect("edge target missing from all_colors");
                    *deg -= 1;
                    if *deg == 0 {
                        ready.insert(dst);
                    }
                }
            }
        }

        if order.len() != all_colors.len() {
            let placed: HashSet<usize> = order.iter().copied().collect();
            let mut stuck: Vec<usize> = all_colors.iter().copied()
                .filter(|c| !placed.contains(c))
                .collect();
            stuck.sort_unstable();
            let example_edge = color_edges.iter()
                .filter(|(src, _)| stuck.contains(src))
                .find_map(|(&src, dsts)| {
                    dsts.iter().copied().find(|d| stuck.contains(d)).map(|dst| (src, dst))
                });
            panic!(
                "topological_color_order: colors {:?} do not form a DAG (cycle detected){}",
                stuck,
                example_edge
                    .map(|(a, b)| format!(" — example edge: color {a} -> color {b}"))
                    .unwrap_or_default(),
            );
        }

        order
    }

```

- [ ] **Step 5: Run the tests to verify they pass**

Run: `cargo test -p hwsim --lib pb_pnr::test::topological_color_order -- --nocapture`
Expected: `test result: ok. 4 passed; 0 failed; ...` (the three ordering tests plus the `#[should_panic]` cycle test).

- [ ] **Step 6: Commit**

```bash
cd /Users/konstantinhossfeld/git/kunle/elasticy-rebuttal/hwsim
git add src/pb_pnr.rs
git commit -m "$(cat <<'EOF'
Add topological_color_order: deterministic Kahn's-algorithm sort

Pure function over a color dependency graph, with deterministic
tie-breaking (ascending color id) for reproducibility, and a clear
panic if the input isn't actually acyclic. First step toward deriving
phase order automatically instead of requiring a hand-written list.
EOF
)"
```

---

### Task 2: `derive_topological_phases` + `run_dag_scheduled_placement` + integration test

**Files:**
- Modify: `src/pb_pnr.rs` (insert after Task 1's new tests, still before `run_phased_placement`)

**Interfaces:**
- Consumes: `topological_color_order` (Task 1); `placer::detect_cross_context_blocking`, `load_graph_before_downtile_with_groups_and_options`, `apply_protobuf_colors`, `Downtiler::downtile`, `SiluToExpPass`, `ExpToTaylorPass`, `PartitionToTreePass`, `ReassembleToTreePass`, `EagerMergeToTreePass`, `BroadcastToTreePass`, `propagate_contexts`, `run_packing`, `ensure_port_safe`, `run_phased_placement_with_options` (all pre-existing in this same file, unmodified).
- Produces: `fn derive_topological_phases(pb_file: &str, par_factor: usize, options: GraphLoadOptions) -> Vec<(String, Vec<usize>)>` and `fn run_dag_scheduled_placement(pb_file: &str, par_factor: usize, options: GraphLoadOptions)`. Nothing later depends on these — this is the last task.

**Important context for this task:** `run_phased_placement_with_options` runs three pre-downtile passes that need a `phases` list *before* downtiling even happens — `push_straddling_bufferize_to_consumer`, `push_straddling_broadcast_to_consumer`, `insert_rank3_bufferize_at_phase_boundaries` (`src/pb_pnr.rs`, called right after `apply_protobuf_colors` inside `run_phased_placement_with_options`). `derive_topological_phases` doesn't have a `phases` list yet — deriving one is its whole job — so it **skips these three passes** and computes the color dependency graph from the "unsmoothed" graph instead. This is a deliberate, documented simplification: those three passes only relocate a few straddling `Bufferize`/`Broadcast` nodes to align with their consumer's phase, which can only shorten already-implied dependency chains, not invert them — so a topological order valid for the unsmoothed graph should remain valid once the derived phases are fed back through the real, prelude-adjusted pipeline in `run_phased_placement_with_options`. That function's own cross-phase verification (the `"✓ All cross-phase blocking groups placed correctly."` / `"*** N issue(s) found!"` printout, `src/pb_pnr.rs` inside `run_phased_placement_with_options`) is the check that this assumption actually held for a given graph — it's diagnostic-only (prints, doesn't panic) since that's how the reused function already behaves; this task doesn't change that.

- [ ] **Step 1: Write the integration test**

Find this exact text (from Task 1, now the last thing before `run_phased_placement`'s doc comment):

```rust
    #[test]
    #[should_panic(expected = "do not form a DAG")]
    fn topological_color_order_panics_on_cycle() {
        let all_colors: HashSet<usize> = [0usize, 1].into_iter().collect();
        let color_edges: HashMap<usize, HashSet<usize>> = [
            (0usize, [1usize].into_iter().collect()),
            (1usize, [0usize].into_iter().collect()),
        ].into_iter().collect();

        topological_color_order(&all_colors, &color_edges);
    }

    /// Run per-phase placement: group protobuf contexts into phases,
    /// then place each phase independently on the given fabric.
```

Replace with:

```rust
    #[test]
    #[should_panic(expected = "do not form a DAG")]
    fn topological_color_order_panics_on_cycle() {
        let all_colors: HashSet<usize> = [0usize, 1].into_iter().collect();
        let color_edges: HashMap<usize, HashSet<usize>> = [
            (0usize, [1usize].into_iter().collect()),
            (1usize, [0usize].into_iter().collect()),
        ].into_iter().collect();

        topological_color_order(&all_colors, &color_edges);
    }

    #[test]
    fn dag_scheduled_placement_full_decode_stitched_tile_d_32() {
        run_dag_scheduled_placement(
            "../examples/full_decode_stitched/tile_d_32/full_decoder_tile_d_32.pb",
            1,
            GraphLoadOptions::default(),
        );
    }

    /// Run per-phase placement: group protobuf contexts into phases,
    /// then place each phase independently on the given fabric.
```

- [ ] **Step 2: Run it to confirm it fails to compile (functions don't exist yet)**

Run: `cargo build --lib -p hwsim 2>&1 | grep "cannot find function"`
Expected: `error[E0425]: cannot find function `run_dag_scheduled_placement` in this scope`.

- [ ] **Step 3: Implement `derive_topological_phases` and `run_dag_scheduled_placement`**

Find this exact text (immediately before the new integration test from Step 1):

```rust
    #[test]
    fn dag_scheduled_placement_full_decode_stitched_tile_d_32() {
```

Insert immediately before it:

```rust
    /// Build the dependency DAG over a step program's colors (contexts) and
    /// derive a valid phase order from it — one color per phase, in
    /// topological order — instead of requiring `phases` to be hand-written.
    ///
    /// Runs the same load -> downtile -> cleanup passes -> pack ->
    /// ensure_port_safe prefix `run_phased_placement_with_options` uses
    /// internally, but WITHOUT its `push_straddling_bufferize_to_consumer` /
    /// `push_straddling_broadcast_to_consumer` /
    /// `insert_rank3_bufferize_at_phase_boundaries` prelude — those need a
    /// phases list already, which is exactly what this function is
    /// computing. Skipping them means the derived order is based on
    /// "unsmoothed" cross-context edges; `run_phased_placement_with_options`'s
    /// own cross-phase verification printout is the check that this
    /// assumption held once the derived phases are fed back through the
    /// real, prelude-adjusted pipeline.
    fn derive_topological_phases(
        pb_file: &str,
        par_factor: usize,
        options: GraphLoadOptions,
    ) -> Vec<(String, Vec<usize>)> {
        let hardware_tile_size = 16;

        let (mut nodes, op_groups) = load_graph_before_downtile_with_groups_and_options(pb_file, options);
        apply_protobuf_colors(&mut nodes, &op_groups);

        let mut graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
        graph = SiluToExpPass::run(graph);
        graph = ExpToTaylorPass::run(graph);
        let max_fan = 3;
        graph = PartitionToTreePass::run(graph, max_fan);
        graph = ReassembleToTreePass::run(graph, max_fan);
        graph = EagerMergeToTreePass::run(graph, 2);
        graph = BroadcastToTreePass::run(graph, max_fan);
        propagate_contexts(&mut graph);

        let (all_nodes, packed_groups) = run_packing(graph, "packing_sweep_results_multi_detailed.csv");
        let safe_packed = ensure_port_safe(&all_nodes, packed_groups);

        let group_ctxs: Vec<usize> = safe_packed.iter().map(|(_, nids, _)| {
            nids.iter()
                .filter_map(|&nid| all_nodes[nid].get_meta().context)
                .next()
                .unwrap_or(0)
        }).collect();

        let group_context_map: HashMap<usize, usize> = group_ctxs.iter()
            .enumerate()
            .map(|(gid, &ctx)| (gid, ctx))
            .collect();

        let cross_blocked = placer::detect_cross_context_blocking(&all_nodes, &safe_packed, &group_context_map);

        // Collapse group-level blocking into color-level edges: color A ->
        // color B iff some group whose context is A blocks a group whose
        // context is B.
        let all_colors: HashSet<usize> = group_ctxs.iter().copied().collect();
        let mut color_edges: HashMap<usize, HashSet<usize>> = HashMap::new();
        for (&gid, blocked_ctxs) in &cross_blocked {
            let src_color = group_ctxs[gid];
            for &dst_color in blocked_ctxs {
                if dst_color != src_color {
                    color_edges.entry(src_color).or_default().insert(dst_color);
                }
            }
        }

        println!(
            "\nDerived color DAG: {} colors, {} cross-color edges",
            all_colors.len(),
            color_edges.values().map(|d| d.len()).sum::<usize>(),
        );

        let order = topological_color_order(&all_colors, &color_edges);
        println!("Topological phase order: {:?}", order);

        order.into_iter().map(|c| (format!("color_{c}"), vec![c])).collect()
    }

    /// Automatically derive a phase order from the graph's own color
    /// dependency DAG (see `derive_topological_phases`) and place it onto
    /// `placer::default_fabric()` via the existing, unmodified
    /// `run_phased_placement_with_options` — no hand-written `phases` list
    /// required. Also produces `run_phased_placement_with_options`'s
    /// existing `write_phase_graph_html` visualization as a side effect.
    fn run_dag_scheduled_placement(pb_file: &str, par_factor: usize, options: GraphLoadOptions) {
        let owned_phases = derive_topological_phases(pb_file, par_factor, options.clone());
        let phases: Vec<(&str, Vec<usize>)> = owned_phases.iter()
            .map(|(name, ctxs)| (name.as_str(), ctxs.clone()))
            .collect();
        run_phased_placement_with_options(pb_file, par_factor, &phases, options);
    }

```

- [ ] **Step 4: Build**

Run: `cargo build --lib -p hwsim`
Expected: succeeds with no errors.

- [ ] **Step 5: Run the integration test for real**

Run: `cargo test -p hwsim --lib -- --exact pb_pnr::test::dag_scheduled_placement_full_decode_stitched_tile_d_32 --nocapture --test-threads=1`

Expected: `test result: ok. 1 passed; 0 failed; ...`, with printed output including `Derived color DAG: 15 colors, N cross-color edges`, `Topological phase order: [...]`, and — from the reused `run_phased_placement_with_options` — a `_phase_graph.html` write and ideally `✓ All cross-phase blocking groups placed correctly.` This may take some time (real placement annealing runs per phase), but each phase here has far fewer groups than the earlier single-phase Gina work this session, so it should be substantially faster than that ~150s run.

If it does not pass, **do not force a workaround** — these are real, reportable findings, not bugs in this task's code, and they map to the plan's own documented failure modes:
- Panic containing `"do not form a DAG"` → the color dependencies in this specific graph genuinely contain a cycle. Report which colors and the example edge from the panic message; this is expected, correct behavior for that outcome, not something to catch and hide.
- Panic from inside `run_phased_placement_with_options` (e.g. `"ran out of tiles for backward-blocking group"` or a per-context demand assertion) → the derived order, once run through the real prelude-adjusted pipeline, doesn't fit `default_fabric()`. This is exactly the "fail loudly on fit failure" behavior from the spec — report it, don't add a fallback.
- Printed `"*** N issue(s) found!"` (not a panic) instead of `"✓ All cross-phase blocking groups placed correctly."` → the "skip the prelude passes" simplification in `derive_topological_phases` didn't hold for this graph (a real, documented risk called out above). Report this finding — it identifies a case where the derived order needs the prelude-aware computation this task deliberately deferred, not something to silently patch here.

- [ ] **Step 6: Commit**

```bash
cd /Users/konstantinhossfeld/git/kunle/elasticy-rebuttal/hwsim
git add src/pb_pnr.rs
git commit -m "$(cat <<'EOF'
Derive phase order automatically from the color dependency DAG

Adds derive_topological_phases (builds the color graph from the same
detect_cross_context_blocking signal run_phased_placement_with_options
already uses, then topologically sorts it) and run_dag_scheduled_placement
(feeds the result into that existing, unmodified function). One color
per phase; targets default_fabric() since that's already hardcoded
there. First example: full_decode_stitched/tile_d_32.
EOF
)"
```

---

## Self-Review Notes

- **Spec coverage:** "Build the DAG" and "topologically sort it" → Task 1 (`topological_color_order`). "Map it in time onto our fabric" targeting `default_fabric()`, reusing the existing pipeline, and getting the visualization for free → Task 2 (`derive_topological_phases` + `run_dag_scheduled_placement`, unmodified call into `run_phased_placement_with_options`). Fail-loudly on both a cycle and a fit failure → covered (cycle: `topological_color_order`'s panic, tested directly in Task 1; fit failure: inherited from the reused function, exercised — not newly implemented — in Task 2's integration test). Deterministic ordering → `topological_color_order_is_deterministic_for_a_diamond` in Task 1. Test target confirmed to have 15 real colors → Task 2's integration test.
- **Placeholder scan:** none. The one thing intentionally left unresolved (what to do if the "skip the prelude passes" assumption doesn't hold for a given graph) is called out explicitly with a concrete diagnostic to look for and an explicit instruction not to work around it speculatively — matching the spec's own non-goal of automatic recovery, not a gap in the plan.
- **Type consistency:** `topological_color_order(&HashSet<usize>, &HashMap<usize, HashSet<usize>>) -> Vec<usize>` (Task 1) is called with exactly that shape from `derive_topological_phases` (Task 2: `all_colors: HashSet<usize>`, `color_edges: HashMap<usize, HashSet<usize>>`). `derive_topological_phases -> Vec<(String, Vec<usize>)>` is converted to `Vec<(&str, Vec<usize>)>` in `run_dag_scheduled_placement` before being passed to `run_phased_placement_with_options(pb_file: &str, par_factor: usize, phases: &[(&str, Vec<usize>)], options: GraphLoadOptions)` — signature confirmed against the current source (`src/pb_pnr.rs`) before writing this plan.

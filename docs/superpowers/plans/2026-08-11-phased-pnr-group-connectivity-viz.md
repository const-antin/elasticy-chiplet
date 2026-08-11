# Compact Group-Connectivity Visualization Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Emit one compact DOT file per phased-PnR run showing every post-port-safe-split packed group as a node and every inter-group `Connection` as an edge, colored by phase.

**Architecture:** A new free function `write_group_phase_dot` in `hwsim/src/hwsim/passes/placer.rs` builds the DOT text from `GroupInfo`/`Connection` data plus a per-group phase index and phase-name list. `run_phased_placement` (`hwsim/src/phased_pnr.rs`) — the single pipeline entry point for both declared-phase programs and the auto-split fallback — calls it once, right after it already computes `groups`, `connections`, and the group→phase mapping, and before per-phase placement begins.

**Tech Stack:** Rust (hwsim crate), Graphviz DOT text format (no rendering — file output only).

## Global Constraints

- Palette is the dataviz skill's validated 8-slot categorical palette, fixed order, assigned to phases by index: `#2a78d6` (blue), `#eb6834` (orange), `#1baf7a` (aqua), `#eda100` (yellow), `#e87ba4` (magenta), `#008300` (green), `#4a3aa7` (violet), `#e34948` (red). Cycle with `% 8` past 8 phases.
- A group with no resolvable phase (defensive fallback, shouldn't occur in practice) gets `#CCCCCC`.
- Same-phase edges: color `#c3c2b7`, `penwidth=0.6`. Cross-phase edges: color `#0b0b0b`, `penwidth=2.0`.
- Output is a `.dot` file only — no shelling out to `dot`/`neato` to render it (per design decision; matches `graph_packing.dot` / `graph_downtiled.dot`, which are also DOT-only today).
- File path: `{out_dir}/graph_groups_by_phase.dot` (i.e. `{output_name}_groups_by_phase.dot`, matching the existing `write_packing_dot`/`write_packing_summary` naming convention in the same function).
- No change to the monolithic (non-phased) path in `hwsim/src/bin/pnr.rs`.
- **`hwsim` is a git submodule with pre-existing, unrelated uncommitted work** (a separate `feature/dfsim-operator-port` WIP touching `src/pb_pnr.rs`, `src/hwsim/passes/packed_packing.rs`, `src/bin/pnr.rs`, and other files). Every commit in this plan is made **inside the hwsim repo** (`git -C hwsim ...`), staging **only the exact file(s) this task modifies** — never `git add hwsim` from the outer repo (wrong semantics for a submodule — stages a gitlink pointer, not file contents) and never `git add -A` / `git add .` inside hwsim (sweeps the unrelated WIP into the commit). Do not touch, stage, or commit any hwsim file this plan doesn't name.
- **`cargo test` (the full, unfiltered suite) is already broken on this baseline, before any change in this plan.** Confirmed by running it prior to Task 1: it aborts with `SIGABRT` (`error: test failed ... signal: 6`) partway through and never reaches a `test result:` summary line, and several tests fail even before the abort — including 4 pre-existing failures already inside `hwsim::passes::placer::tests` (`test_realistic_mixtral_placement`, `test_multi_cluster_shared_groups`, `test_co_optimize_mixtral`, `test_synthetic_placement`; `test_4x4_linear_chain` passes) — all unrelated to this feature (part of the `feature/dfsim-operator-port` WIP). **Never use the full `cargo test` suite to judge this plan's correctness.** Use targeted filters instead (`cargo test <substring>`), which run deterministically and are unaffected by the unrelated abort: `test_write_group_phase_dot_colors_by_phase` for Task 1's new test, and `phased_pnr::tests::` for Task 2 (3 pre-existing tests there, all passing at baseline: `read_phases_from_pb_decodes_phases_field`, `read_phases_from_pb_empty_when_unset`, `read_phases_from_serialized_example_pb`).

---

### Task 1: `write_group_phase_dot` in `placer.rs`

**Files:**
- Modify: `hwsim/src/hwsim/passes/placer.rs:2608` (insert new function after `impl PlacementResult` closes, before the `// TESTS` section header at line 2610)
- Modify: `hwsim/src/hwsim/passes/placer.rs:3011` (insert new test inside `mod tests`, immediately before its closing `}`)

**Interfaces:**
- Produces: `pub fn write_group_phase_dot(out_path: &str, groups: &[GroupInfo], connections: &[Connection], group_phase: &[usize], phase_names: &[String])` — `group_phase` is indexed by `GroupInfo.id` (use `usize::MAX` for "no phase"); `phase_names` is indexed by phase index. Writes the DOT text to `out_path` and prints a `"Group connectivity DOT (colored by phase) written to {out_path}"` line on success (mirrors the `Ok`/`Err` println/eprintln pattern used by `write_packing_dot`/`write_packing_summary` elsewhere in this codebase).
- Consumes: `GroupInfo { id: usize, tile_type: TileType }` and `Connection { src: usize, dst: usize, weight: u32 }` (both already defined earlier in `placer.rs`), and `TileType::short_name(&self) -> &'static str`.

- [ ] **Step 1: Write the failing test**

Open `hwsim/src/hwsim/passes/placer.rs`, find the end of `mod tests` (the file ends at line 3012 with `}` closing that module, right after `test_4x4_linear_chain`'s closing `}` at line 3011). Insert this test immediately before that final `}`:

```rust
    #[test]
    fn test_write_group_phase_dot_colors_by_phase() {
        use TileType::*;

        // 3 groups in phase 0, 3 in phase 1, 1 with no phase (defensive case).
        let groups: Vec<GroupInfo> = vec![
            GroupInfo { id: 0, tile_type: IO },
            GroupInfo { id: 1, tile_type: CU },
            GroupInfo { id: 2, tile_type: PMU },
            GroupInfo { id: 3, tile_type: IO },
            GroupInfo { id: 4, tile_type: CU },
            GroupInfo { id: 5, tile_type: PMU },
            GroupInfo { id: 6, tile_type: MU },
        ];
        let group_phase: Vec<usize> = vec![0, 0, 0, 1, 1, 1, usize::MAX];
        let phase_names: Vec<String> = vec!["phase_a".to_string(), "phase_b".to_string()];

        let connections = vec![
            Connection { src: 0, dst: 1, weight: 2 }, // same-phase (phase 0)
            Connection { src: 0, dst: 1, weight: 3 }, // duplicate pair, must merge into one edge
            Connection { src: 2, dst: 3, weight: 1 }, // cross-phase (0 -> 1)
        ];

        let out_path = "test_write_group_phase_dot_colors_by_phase.dot";
        write_group_phase_dot(out_path, &groups, &connections, &group_phase, &phase_names);

        let dot = std::fs::read_to_string(out_path).expect("dot file should have been written");

        // One cluster per phase, labeled with the phase name.
        assert!(dot.contains("subgraph cluster_0"));
        assert!(dot.contains("label=\"phase_a\""));
        assert!(dot.contains("subgraph cluster_1"));
        assert!(dot.contains("label=\"phase_b\""));

        // Groups are filled with their phase's palette color (slot 1 = blue, slot 2 = orange).
        assert!(dot.contains("g0 [label=\"g0\\nIO\", fillcolor=\"#2a78d6\"]"));
        assert!(dot.contains("g3 [label=\"g3\\nIO\", fillcolor=\"#eb6834\"]"));

        // The group with no assigned phase falls back to gray.
        assert!(dot.contains("g6 [label=\"g6\\nMU\", fillcolor=\"#CCCCCC\"]"));

        // Duplicate same-pair connections merge into a single edge.
        assert_eq!(dot.matches("g0 -> g1").count(), 1);
        assert!(dot.contains("g0 -> g1 [color=\"#c3c2b7\", penwidth=0.6]"));

        // The cross-phase connection is drawn bold and dark.
        assert!(dot.contains("g2 -> g3 [color=\"#0b0b0b\", penwidth=2]"));

        // A legend maps each color back to its phase name.
        assert!(dot.contains("subgraph cluster_legend"));
        assert!(dot.contains("legend_0 [label=\"phase_a\", fillcolor=\"#2a78d6\""));
        assert!(dot.contains("legend_1 [label=\"phase_b\", fillcolor=\"#eb6834\""));

        let _ = std::fs::remove_file(out_path);
    }
```

- [ ] **Step 2: Run test to verify it fails**

Run: `(cd hwsim && cargo test test_write_group_phase_dot_colors_by_phase 2>&1 | tail -30)`
Expected: FAIL to compile, with an error like `cannot find function `write_group_phase_dot` in this scope`.

- [ ] **Step 3: Write the minimal implementation**

In `hwsim/src/hwsim/passes/placer.rs`, right after line 2608 (the `}` that closes `impl PlacementResult`) and before the `// TESTS` banner comment at line 2610, insert:

```rust
/// Write a compact DOT visualization of the post-port-safe-split packed
/// groups and their inter-group connections, colored by phase. Called once
/// per `run_phased_placement` run, before per-phase placement begins, so it
/// captures the auto-split fallback's output as well as declared phases.
pub fn write_group_phase_dot(
    out_path: &str,
    groups: &[GroupInfo],
    connections: &[Connection],
    group_phase: &[usize],
    phase_names: &[String],
) {
    const PALETTE: [&str; 8] = [
        "#2a78d6", "#eb6834", "#1baf7a", "#eda100",
        "#e87ba4", "#008300", "#4a3aa7", "#e34948",
    ];
    const NO_PHASE_COLOR: &str = "#CCCCCC";
    const SAME_PHASE_EDGE: &str = "#c3c2b7";
    const CROSS_PHASE_EDGE: &str = "#0b0b0b";

    fn phase_color(phase: usize, palette: &[&str; 8]) -> &'static str {
        if phase == usize::MAX {
            NO_PHASE_COLOR
        } else {
            palette[phase % palette.len()]
        }
    }

    fn group_phase_of(group_phase: &[usize], id: usize) -> usize {
        group_phase.get(id).copied().unwrap_or(usize::MAX)
    }

    let mut dot = String::new();
    dot.push_str("digraph groups_by_phase {\n");
    dot.push_str("  rankdir=LR;\n");
    dot.push_str("  graph [nodesep=\"0.25\", ranksep=\"0.4\", fontname=\"Courier\"];\n");
    dot.push_str("  node [shape=box, style=filled, fontname=\"Courier\", fontsize=8, width=0.35, height=0.3];\n");
    dot.push_str("  edge [fontname=\"Courier\", fontsize=8];\n\n");

    for (phase_idx, phase_name) in phase_names.iter().enumerate() {
        let color = phase_color(phase_idx, &PALETTE);
        dot.push_str(&format!("  subgraph cluster_{phase_idx} {{\n"));
        dot.push_str(&format!("    label=\"{phase_name}\";\n"));
        dot.push_str("    style=dashed;\n");
        dot.push_str(&format!("    color=\"{color}\";\n"));
        for g in groups {
            if group_phase_of(group_phase, g.id) == phase_idx {
                dot.push_str(&format!(
                    "    g{0} [label=\"g{0}\\n{1}\", fillcolor=\"{2}\"];\n",
                    g.id, g.tile_type.short_name(), color
                ));
            }
        }
        dot.push_str("  }\n\n");
    }

    for g in groups {
        if group_phase_of(group_phase, g.id) == usize::MAX {
            dot.push_str(&format!(
                "  g{0} [label=\"g{0}\\n{1}\", fillcolor=\"{2}\"];\n",
                g.id, g.tile_type.short_name(), NO_PHASE_COLOR
            ));
        }
    }

    let mut merged: std::collections::BTreeMap<(usize, usize), u32> =
        std::collections::BTreeMap::new();
    for c in connections {
        *merged.entry((c.src, c.dst)).or_insert(0) += c.weight;
    }

    dot.push_str("\n  // Connections\n");
    for (&(src, dst), _weight) in &merged {
        let (color, penwidth) =
            if group_phase_of(group_phase, src) != group_phase_of(group_phase, dst) {
                (CROSS_PHASE_EDGE, 2.0)
            } else {
                (SAME_PHASE_EDGE, 0.6)
            };
        dot.push_str(&format!(
            "  g{src} -> g{dst} [color=\"{color}\", penwidth={penwidth}];\n"
        ));
    }

    dot.push_str("\n  subgraph cluster_legend {\n");
    dot.push_str("    label=\"Phases\";\n");
    dot.push_str("    style=solid;\n");
    dot.push_str("    color=\"#c3c2b7\";\n");
    let mut prev_legend_node: Option<String> = None;
    for (phase_idx, phase_name) in phase_names.iter().enumerate() {
        let node_id = format!("legend_{phase_idx}");
        let color = phase_color(phase_idx, &PALETTE);
        dot.push_str(&format!(
            "    {node_id} [label=\"{phase_name}\", fillcolor=\"{color}\", shape=box];\n"
        ));
        if let Some(prev) = &prev_legend_node {
            dot.push_str(&format!("    {prev} -> {node_id} [style=invis];\n"));
        }
        prev_legend_node = Some(node_id);
    }
    dot.push_str("  }\n");

    dot.push_str("}\n");

    match std::fs::write(out_path, &dot) {
        Ok(_) => println!("Group connectivity DOT (colored by phase) written to {out_path}"),
        Err(e) => eprintln!("Failed to write {out_path}: {e}"),
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `(cd hwsim && cargo test test_write_group_phase_dot_colors_by_phase 2>&1 | tail -30)`
Expected: PASS (`test hwsim::passes::placer::tests::test_write_group_phase_dot_colors_by_phase ... ok`).

- [ ] **Step 5: Commit**

Commit *inside* the hwsim repo, staging only the one file this task touched (hwsim has unrelated uncommitted WIP on other files — see Global Constraints — do not stage or commit anything else):

```bash
git -C hwsim add src/hwsim/passes/placer.rs
git -C hwsim commit -m "feat(hwsim): add write_group_phase_dot for compact group-connectivity viz"
```

---

### Task 2: Wire into `run_phased_placement` and validate end-to-end

**Files:**
- Modify: `hwsim/src/phased_pnr.rs:1276` (insert new code between the `ctx_to_phase` build loop and the `blocked_in_phase` computation)

**Interfaces:**
- Consumes: `placer::write_group_phase_dot(out_path: &str, groups: &[GroupInfo], connections: &[Connection], group_phase: &[usize], phase_names: &[String])` from Task 1 (already `pub`, and `placer::{self, TileType}` is already imported at the top of `phased_pnr.rs`, so no new `use` is needed).
- Produces: `{out_dir}/graph_groups_by_phase.dot` on every `run_phased_placement` call (both declared-phase and auto-split-fallback programs).

- [ ] **Step 1: Insert the call site**

In `hwsim/src/phased_pnr.rs`, find this existing block (currently at lines 1271-1276):

```rust
    let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();
    for (phase_idx, ph) in phases.iter().enumerate() {
        for &g in &ph.group_ids {
            ctx_to_phase.insert(g as usize, phase_idx);
        }
    }
```

Immediately after it (still before the following `let mut blocked_in_phase: HashMap<usize, HashSet<usize>> = HashMap::new();` line), insert:

```rust
    let group_phase: Vec<usize> = group_ctxs
        .iter()
        .map(|ctx| ctx_to_phase.get(ctx).copied().unwrap_or(usize::MAX))
        .collect();
    let phase_names: Vec<String> = phases.iter().map(|p| p.name.clone()).collect();
    placer::write_group_phase_dot(
        &format!("{output_name}_groups_by_phase.dot"),
        &groups,
        &connections,
        &group_phase,
        &phase_names,
    );
```

- [ ] **Step 2: Build hwsim**

Run: `(cd hwsim && cargo build --bin pnr 2>&1 | tail -40)`
Expected: builds cleanly (no errors, warnings only if any pre-existing).

- [ ] **Step 3: Run targeted tests for regressions**

Do **not** run the bare, unfiltered `cargo test` — see Global Constraints: it already aborts with `SIGABRT` on this baseline for reasons unrelated to this change, and never reaches a `test result:` summary. Instead run the two targeted filters that matter for this task:

Run: `(cd hwsim && cargo test phased_pnr::tests:: 2>&1 | tail -30)`
Expected: `read_phases_from_pb_decodes_phases_field`, `read_phases_from_pb_empty_when_unset`, `read_phases_from_serialized_example_pb` all pass (these predate this task and don't exercise `run_phased_placement`, so they should be unaffected — this just confirms the module still compiles and nothing else in it broke).

Run: `(cd hwsim && cargo test test_write_group_phase_dot_colors_by_phase 2>&1 | tail -20)`
Expected: still passes (confirms Task 1's function/test are unaffected by this task's wiring change).

- [ ] **Step 4: Run the actual pipeline end-to-end**

Run: `python3.11 scripts/run_flow.py -p dynamic_combined_elasticy -x`
Expected: exits 0 (or with the same pre-existing exit status this command already has today — this change adds a file write, it does not alter placement/codegen behavior). The log should still show `[pnr] auto-split into 4 phase(s) ...` and `Groups after port-safe splitting: 130 (was 130)` as before, plus a new line: `Group connectivity DOT (colored by phase) written to .../example/out/dynamic_combined_elasticy/hwsim/graph_groups_by_phase.dot`.

- [ ] **Step 5: Verify the output file's contents**

Run:
```bash
f=example/out/dynamic_combined_elasticy/hwsim/graph_groups_by_phase.dot
grep -c "^  g[0-9]* -> g[0-9]*" "$f"        # inter-group edges present
grep -c "subgraph cluster_" "$f"            # 4 phase clusters + 1 legend cluster = 5
grep "label=\"color_" "$f"                  # phase names present as cluster labels
grep -c "fillcolor=\"#2a78d6\"\|fillcolor=\"#eb6834\"\|fillcolor=\"#1baf7a\"\|fillcolor=\"#eda100\"" "$f"  # groups colored from the 4-phase slice of the palette
```
Expected: all four `grep` commands return non-zero counts / non-empty output; the `label=\"color_` line shows all 4 phase names from the earlier `run_flow.log` (`color_1`, `color_2`, `color_3`, `color_0_color_4_color_5_color_6_color_7`).

- [ ] **Step 6: Sanity-render it (verification only — not part of the shipped feature)**

Run: `dot -Tsvg "$f" -o /tmp/graph_groups_by_phase.svg 2>&1`
Expected: exits 0 with no DOT syntax errors (this confirms the generated DOT is well-formed even though the feature itself doesn't auto-render it). If `dot` reports a syntax error, fix `write_group_phase_dot` and re-run from Step 2.

- [ ] **Step 7: Commit**

Commit *inside* the hwsim repo, staging only the one file this task touched (same caveat as Task 1 Step 5 — hwsim has unrelated uncommitted WIP on other files that must not be swept in):

```bash
git -C hwsim add src/phased_pnr.rs
git -C hwsim commit -m "feat(hwsim): emit group-connectivity DOT colored by phase in run_phased_placement"
```

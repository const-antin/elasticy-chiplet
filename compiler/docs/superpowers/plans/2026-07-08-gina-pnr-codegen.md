# Gina graphs through pb_pnr to Bluespec codegen — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Get one Gina-exported `.pb` graph (`examples/full_decode_stitched/tile_d_32/full_decoder_tile_d_32.pb`) through packing, placement, and Bluespec codegen, ending with a real `PackedConfigs.bsv` written to disk — closing the gap between `parse_updated_graphs_from_gina.rs` (which today stops at dataflow simulation) and the real pb_pnr flow.

**Architecture:** Two small refactors deduplicate logic that currently exists as diverging private copies in `hwsim/src/bin/pnr.rs` and `hwsim/src/pb_pnr.rs` (`ensure_port_safe`, `build_fabric`), promoting each to a single public function in `hwsim/src/simple_step_perf_parser.rs`. A third change adds a new pipeline function + one `#[ignore]`d test to `hwsim/src/test/parse_updated_graphs_from_gina.rs` that mirrors the existing `run_pipeline`/`run_pb_pnr_with_options` shape (load → Gina's `PushTranspose` fixup → downtile → cleanup passes → pack → port-safe → fabric-size → place → codegen), using an unfolded (one-tile-per-group) fabric since phase-folding is explicitly out of scope for this pass.

**Tech Stack:** Rust, `dam` simulation framework, existing `hwsim` crate passes (`placer`, `packed_packing`, `packed_codegen`).

## Global Constraints

- Spec: `hwsim/docs/superpowers/specs/2026-07-08-gina-pnr-codegen-design.md`.
- Success = Rust-side only: `run_bluespec_codegen` completes and `PackedConfigs.bsv` exists and contains `package PackedConfigs;`. No `bsc` invocation, no wiring into the `elasticy-*` hardware repos.
- Every `run_packing` call site in this codebase uses the literal CSV filename `"packing_sweep_results_multi_detailed.csv"` (a checked-in, pre-computed packing-template ranking table that `rescore_and_display` **reads**, not writes — do not invent a new path here).
- `run_bluespec_codegen`'s `file_name` argument becomes a directory: internally `ConvertPackedToDynamicBluespecPass` does `std::fs::write(format!("{}/PackedConfigs.bsv", file_name.replace(".pb","") + "/"), ...)` with **no `create_dir_all` of its own** — the directory named by `file_name` (with any `.pb` suffix stripped) must already exist before calling it.
- Only add code required for this pass. Phase-folding / `order_idx` / compiling with `bsc` are explicitly deferred — do not attempt them here.

All file paths below are relative to `/Users/konstantinhossfeld/git/kunle/elasticy-rebuttal/hwsim`.

---

### Task 1: Promote `ensure_port_safe` to a shared public function

**Files:**
- Modify: `src/simple_step_perf_parser.rs` (insert new code after line 2189, before `pub fn run_placement`)
- Modify: `src/pb_pnr.rs:1-24,34,88-611` (delete the private copy + its unit test; add an import)
- Modify: `src/bin/pnr.rs` (delete the private copy; remove now-unused imports; add a shared import)
- Test: the moved unit test, run via `cargo test`

**Interfaces:**
- Produces: `pub fn ensure_port_safe(nodes: &Vec<Box<dyn crate::hwsim::graph::nodes::Node>>, groups: Vec<(String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>)>) -> Vec<(String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>)>` in `crate::simple_step_perf_parser`. This is the exact same tuple shape as the `PackedGroups` type alias already defined in that file (`pub type PackedGroups = Vec<(String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>)>;`), spelled out rather than aliased to keep this a pure move (zero behavior change).

- [ ] **Step 1: Confirm the exact current text of `pb_pnr.rs`'s copy (sanity check before cutting)**

Run: `sed -n '26,611p' src/pb_pnr.rs | md5` (or `md5sum` on Linux)

Expected: succeeds and prints a hash — just confirms the file hasn't changed since this plan was written. If `pb_pnr.rs` has since changed around these lines, re-read `src/pb_pnr.rs:1-612` before proceeding rather than trusting the line numbers below.

- [ ] **Step 2: Insert the promoted function into `simple_step_perf_parser.rs`**

Find this exact text in `src/simple_step_perf_parser.rs` (the end of `prepare_graph_for_packing`, immediately followed by the doc comment for `run_packing`):

```rust
    nodes
}

/// Run the packing pass on a prepared graph.
/// Returns the (possibly modified) nodes and the packed groups.
pub fn run_packing(nodes: NodeVec, csv_filename: &str) -> (NodeVec, PackedGroups) {
```

Replace it with (inserting the new block between `prepare_graph_for_packing` and `run_packing`, moving `write_packing_dot`/`write_packing_summary`/`run_placement*` untouched — only the text between `nodes\n}` and the `run_packing` doc comment changes):

```rust
    nodes
}

// ========================== Port-safe group splitting ================

use crate::hwsim::graph::nodes::Node;
use crate::hwsim::passes::nodetype::NodeType;
use crate::hwsim::passes::packed_packing::node_to_nodetype;
use crate::hwsim::passes::port_assignment;

const MAX_PORTS: u32 = 4;

/// Try `assign_ports` on the packed groups.  If any group exceeds the
/// port limit, split it into singletons and retry.  Repeats until all
/// groups fit.  Returns a (possibly modified) packed-groups vec.
fn group_degrees(
    nodes: &[Box<dyn Node>],
    groups: &[(String, Vec<usize>, Vec<NodeType>)],
) -> (Vec<usize>, Vec<usize>) {
    use std::collections::HashMap;
    let mut node_to_group: HashMap<usize, usize> = HashMap::new();
    for (gid, (_, nids, _)) in groups.iter().enumerate() {
        for &nid in nids {
            node_to_group.insert(nid, gid);
        }
    }
    let mut node_to_pos: HashMap<usize, usize> = HashMap::new();
    for (_, nids, _) in groups {
        for (pos, &nid) in nids.iter().enumerate() {
            node_to_pos.insert(nid, pos);
        }
    }
    let mut ch_consumer: HashMap<dam::channel::ChannelID, usize> = HashMap::new();
    for (i, n) in nodes.iter().enumerate() {
        for ch in n.get_inputs() { ch_consumer.insert(ch, i); }
    }
    let mut deg_out = vec![0usize; groups.len()];
    let mut deg_in = vec![0usize; groups.len()];
    for (pidx, n) in nodes.iter().enumerate() {
        for ch in n.get_outputs() {
            let Some(&cidx) = ch_consumer.get(&ch) else { continue };
            let Some(&pgid) = node_to_group.get(&pidx) else { continue };
            let Some(&cgid) = node_to_group.get(&cidx) else { continue };
            if pgid != cgid {
                deg_out[pgid] += 1;
                deg_in[cgid] += 1;
            } else {
                let ppos = node_to_pos[&pidx];
                let cpos = node_to_pos[&cidx];
                if ppos >= cpos {
                    deg_out[pgid] += 1;
                    deg_in[cgid] += 1;
                }
            }
        }
    }
    (deg_in, deg_out)
}

fn group_context(nodes: &[Box<dyn Node>], nids: &[usize]) -> Option<usize> {
    nids.iter()
        .filter_map(|&nid| nodes[nid].get_meta().context)
        .next()
}

fn group_meta_capacity(tpl: &[NodeType]) -> usize {
    tpl.iter().filter(|&&nt| nt == NodeType::Meta).count()
}

fn group_meta_usage(nodes: &[Box<dyn Node>], nids: &[usize]) -> usize {
    nids.iter()
        .filter(|&&nid| node_to_nodetype(&nodes[nid]) == NodeType::Meta)
        .count()
}

fn groups_pass_port_checks(
    nodes: &Vec<Box<dyn Node>>,
    groups: &Vec<(String, Vec<usize>, Vec<NodeType>)>,
) -> bool {
    let (deg_in, deg_out) = group_degrees(nodes, groups);
    let port_limit = MAX_PORTS as usize;
    if deg_in.iter().any(|&d| d > port_limit) || deg_out.iter().any(|&d| d > port_limit) {
        return false;
    }

    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        port_assignment::assign_ports(nodes, groups, MAX_PORTS);
    }))
    .is_ok()
}

fn repair_meta_singletons(
    nodes: &Vec<Box<dyn Node>>,
    groups: &mut Vec<(String, Vec<usize>, Vec<NodeType>)>,
) -> bool {
    use std::collections::HashMap;
    let mut ch_consumer: HashMap<dam::channel::ChannelID, usize> = HashMap::new();
    let mut ch_producer: HashMap<dam::channel::ChannelID, usize> = HashMap::new();
    for (i, n) in nodes.iter().enumerate() {
        for ch in n.get_inputs() { ch_consumer.insert(ch, i); }
        for ch in n.get_outputs() { ch_producer.insert(ch, i); }
    }

    let are_adjacent = |host_nids: &[usize], candidate_nid: usize| -> bool {
        host_nids.iter().any(|&host_nid| {
            nodes[host_nid].get_outputs().into_iter().any(|ch| {
                ch_consumer.get(&ch).copied() == Some(candidate_nid)
            }) || nodes[host_nid].get_inputs().into_iter().any(|ch| {
                ch_producer.get(&ch).copied() == Some(candidate_nid)
            })
        })
    };

    let ordering_penalty = |group_nids: &[usize]| -> usize {
        let positions: HashMap<usize, usize> = group_nids.iter().copied().enumerate()
            .map(|(pos, nid)| (nid, pos))
            .collect();
        let mut penalty = 0usize;
        for (pos, &nid) in group_nids.iter().enumerate() {
            for ch in nodes[nid].get_outputs() {
                if let Some(&cidx) = ch_consumer.get(&ch) {
                    if let Some(&cpos) = positions.get(&cidx) {
                        if pos >= cpos {
                            penalty += 1;
                        }
                    }
                }
            }
        }
        penalty
    };

    let mut changed_any = false;

    loop {
        let mut merged_this_round = false;

        for host_gi in 0..groups.len() {
            let host_ctx = group_context(nodes, &groups[host_gi].1);
            let meta_capacity = group_meta_capacity(&groups[host_gi].2);
            let meta_usage = group_meta_usage(nodes, &groups[host_gi].1);
            if meta_capacity <= meta_usage {
                continue;
            }

            // Check if the host template allows a Meta node to be a predecessor
            // of existing CU/ElementWise nodes. In templates like COMPUTE_DIRECT
            // where CU slots precede Meta slots, a Meta predecessor would execute
            // after the CU consumer — violating data flow.
            let host_tpl_types = &groups[host_gi].2;
            let first_meta_slot = host_tpl_types.iter().position(|t| matches!(t, NodeType::Meta));
            let last_ew_slot = host_tpl_types.iter().rposition(|t| matches!(t, NodeType::ElementWise));
            let meta_before_ew = match (first_meta_slot, last_ew_slot) {
                (Some(m), Some(e)) => m < e,
                _ => true, // no conflict possible
            };

            let mut candidate_groups: Vec<usize> = groups.iter().enumerate()
                .filter(|(candidate_gi, (_, nids, _))| {
                    if *candidate_gi == host_gi || nids.len() != 1 {
                        return false;
                    }
                    let candidate_nid = nids[0];
                    if node_to_nodetype(&nodes[candidate_nid]) != NodeType::Meta
                        || group_context(nodes, nids) != host_ctx
                        || !are_adjacent(&groups[host_gi].1, candidate_nid)
                    {
                        return false;
                    }
                    // Reject if this Meta node feeds into an EW/CU node in the host
                    // but the template puts Meta slots after EW slots.
                    if !meta_before_ew {
                        let feeds_into_host = nodes[candidate_nid].get_outputs().iter().any(|ch| {
                            ch_consumer.get(ch).map_or(false, |&cidx| {
                                groups[host_gi].1.contains(&cidx)
                            })
                        });
                        if feeds_into_host { return false; }
                    }
                    true
                })
                .map(|(candidate_gi, _)| candidate_gi)
                .collect();
            candidate_groups.sort_unstable();

            let mut accepted_merge = false;
            for candidate_gi in candidate_groups {
                let candidate_nid = groups[candidate_gi].1[0];
                let host_len = groups[host_gi].1.len();
                let mut best_trial: Option<(usize, Vec<(String, Vec<usize>, Vec<NodeType>)>)> = None;

                for insert_pos in 0..=host_len {
                    let mut merged_nids = groups[host_gi].1.clone();
                    merged_nids.insert(insert_pos, candidate_nid);

                    let mut trial_groups = groups.clone();
                    trial_groups[host_gi].1 = merged_nids;
                    trial_groups.remove(candidate_gi);

                    if groups_pass_port_checks(nodes, &trial_groups) {
                        let penalty = ordering_penalty(&trial_groups[host_gi].1);
                        if best_trial.as_ref().map(|(best_penalty, _)| penalty < *best_penalty).unwrap_or(true) {
                            best_trial = Some((penalty, trial_groups));
                        }
                    }
                }

                if let Some((_penalty, trial_groups)) = best_trial {
                    *groups = trial_groups;
                    changed_any = true;
                    merged_this_round = true;
                    accepted_merge = true;
                }

                if accepted_merge {
                    break;
                }
            }

            if merged_this_round {
                break;
            }
        }

        if !merged_this_round {
            break;
        }
    }

    changed_any
}

/// Repair a packed-groups vec so every group's cross-group in/out degree fits
/// within `MAX_PORTS`, splitting oversized groups into singletons and then
/// re-merging adjacent Meta singletons back into a host group where the
/// hardware template allows it.
pub fn ensure_port_safe(
    nodes: &Vec<Box<dyn Node>>,
    mut groups: Vec<(String, Vec<usize>, Vec<NodeType>)>,
) -> Vec<(String, Vec<usize>, Vec<NodeType>)> {
    use std::collections::{HashMap, HashSet};
    loop {
        let (deg_in, deg_out) = group_degrees(nodes, &groups);
        let port_limit = MAX_PORTS as usize;
        let any_over = deg_in.iter().any(|&d| d > port_limit)
            || deg_out.iter().any(|&d| d > port_limit);
        if !any_over {
            // Degree is fine — validate with full port assignment
            // (catches temporal conflicts the degree check can't see).
            match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                port_assignment::assign_ports(nodes, &groups, MAX_PORTS);
            })) {
                Ok(_) => {
                    if repair_meta_singletons(nodes, &mut groups) {
                        continue;
                    }
                    return groups;
                }
                Err(e) => {
                    // Extract failing group id from panic message
                    let msg = e.downcast_ref::<String>()
                        .map(|s| s.as_str())
                        .or_else(|| e.downcast_ref::<&str>().copied())
                        .unwrap_or("");
                    let fail_gid = msg.split("group ")
                        .nth(1)
                        .and_then(|s| s.split_whitespace().next())
                        .and_then(|s| s.parse::<usize>().ok());
                    if let Some(gid) = fail_gid {
                        if groups[gid].1.len() > 1 {
                            println!("  Temporal conflict at group {gid} '{}' — trimming by 1",
                                groups[gid].0);
                            let (name, nids, nts) = &groups[gid];
                            let mut nids = nids.clone();
                            let evicted_nid = nids.pop().unwrap();
                            // Keep the template types unchanged — nts describes
                            // the hardware tile, not the individual packed nodes.
                            groups[gid] = (name.clone(), nids, nts.clone());
                            // Use the actual node type, not the template slot type,
                            // to classify the singleton (nids and nts can differ in length).
                            let actual_nt = node_to_nodetype(&nodes[evicted_nid]);
                            let singleton = if matches!(actual_nt, NodeType::Meta) {
                                ("PMU_3META_COMPUTE".to_string(), vec![evicted_nid],
                                    vec![NodeType::PMU, NodeType::Meta, NodeType::Meta, NodeType::Meta, NodeType::ElementWise])
                            } else {
                                (actual_nt.name().to_string(), vec![evicted_nid], vec![actual_nt])
                            };
                            groups.push(singleton);
                            continue;
                        }
                    }
                    // Can't fix — propagate
                    std::panic::resume_unwind(e);
                }
            }
        }

        let mut ch_consumer: HashMap<dam::channel::ChannelID, usize> = HashMap::new();
        for (i, n) in nodes.iter().enumerate() {
            for ch in n.get_inputs() { ch_consumer.insert(ch, i); }
        }
        let mut ch_producer: HashMap<dam::channel::ChannelID, usize> = HashMap::new();
        for (i, n) in nodes.iter().enumerate() {
            for ch in n.get_outputs() { ch_producer.insert(ch, i); }
        }

        let make_singleton = |nid: usize, nodes: &Vec<Box<dyn Node>>| -> (String, Vec<usize>, Vec<NodeType>) {
            let nt = node_to_nodetype(&nodes[nid]);
            if matches!(nt, NodeType::Meta) {
                ("PMU_3META_COMPUTE".to_string(), vec![nid],
                    vec![NodeType::PMU, NodeType::Meta, NodeType::Meta, NodeType::Meta, NodeType::ElementWise])
            } else {
                (nt.name().to_string(), vec![nid], vec![nt.clone()])
            }
        };

        // External (in, out) degree for a candidate sub-group.
        let subgroup_degree = |nid_slice: &[usize],
                                ch_consumer: &HashMap<dam::channel::ChannelID, usize>,
                                ch_producer: &HashMap<dam::channel::ChannelID, usize>,
                                nodes: &Vec<Box<dyn Node>>| -> (usize, usize)
        {
            let member: HashSet<usize> = nid_slice.iter().copied().collect();
            let mut d_out = 0usize;
            let mut d_in = 0usize;
            for (pos, &nid) in nid_slice.iter().enumerate() {
                for ch in nodes[nid].get_outputs() {
                    let Some(&cidx) = ch_consumer.get(&ch) else { continue };
                    if !member.contains(&cidx) {
                        d_out += 1;
                    } else {
                        let cpos = nid_slice.iter().position(|&x| x == cidx).unwrap_or(pos + 1);
                        if pos >= cpos { d_out += 1; d_in += 1; }
                    }
                }
                for ch in nodes[nid].get_inputs() {
                    if let Some(&pidx) = ch_producer.get(&ch) {
                        if !member.contains(&pidx) {
                            d_in += 1;
                        }
                    }
                }
            }
            (d_in, d_out)
        };

        // Per-node external edge contribution (used to decide front vs back).
        let node_ext_degree = |nid: usize,
                                member: &HashSet<usize>,
                                ch_consumer: &HashMap<dam::channel::ChannelID, usize>,
                                ch_producer: &HashMap<dam::channel::ChannelID, usize>,
                                nodes: &Vec<Box<dyn Node>>| -> usize
        {
            let mut d = 0usize;
            for ch in nodes[nid].get_outputs() {
                if let Some(&cidx) = ch_consumer.get(&ch) {
                    if !member.contains(&cidx) { d += 1; }
                }
            }
            for ch in nodes[nid].get_inputs() {
                if let Some(&pidx) = ch_producer.get(&ch) {
                    if !member.contains(&pidx) { d += 1; }
                }
            }
            d
        };

        let port_limit = MAX_PORTS as usize;

        // Trim from front or back, one node at a time, until the group fits.
        let mut split_any = false;
        let mut new_groups: Vec<(String, Vec<usize>, Vec<NodeType>)> = Vec::new();
        for (gid, (name, nids, nts)) in groups.iter().enumerate() {
            let needs_split = nids.len() > 1
                && (deg_out[gid] > port_limit || deg_in[gid] > port_limit);
            if !needs_split {
                new_groups.push((name.clone(), nids.clone(), nts.clone()));
                continue;
            }

            let mut remaining_nids = nids.clone();
            let mut evicted_nids: Vec<usize> = Vec::new();

            while remaining_nids.len() > 1 {
                let (d_in, d_out) = subgroup_degree(
                    &remaining_nids, &ch_consumer, &ch_producer, nodes);
                if d_in <= port_limit && d_out <= port_limit { break; }

                let member: HashSet<usize> = remaining_nids.iter().copied().collect();
                let front_ext = node_ext_degree(
                    remaining_nids[0], &member, &ch_consumer, &ch_producer, nodes);
                let back_ext = node_ext_degree(
                    *remaining_nids.last().unwrap(), &member, &ch_consumer, &ch_producer, nodes);

                if front_ext >= back_ext {
                    evicted_nids.push(remaining_nids.remove(0));
                } else {
                    evicted_nids.push(remaining_nids.pop().unwrap());
                }
            }

            println!("  Trimming group {gid} '{}' ({} nodes, in={}, out={}): kept {}, evicted {}",
                name, nids.len(), deg_in[gid], deg_out[gid],
                remaining_nids.len(), evicted_nids.len());

            // Keep the original template types — they describe the hardware tile
            new_groups.push((name.clone(), remaining_nids, nts.clone()));
            for nid in evicted_nids {
                new_groups.push(make_singleton(nid, nodes));
            }
            split_any = true;
        }

        if !split_any {
            // Degree is fine but liveness still fails — split ALL
            // multi-node groups as a last resort
            println!("  Port-safe: splitting all multi-node groups as fallback");
            new_groups.clear();
            for (_, nids, nts) in &groups {
                if nids.len() > 1 {
                    for &nid in nids {
                        new_groups.push(make_singleton(nid, nodes));
                    }
                } else {
                    new_groups.push((nts[0].name().to_string(), nids.clone(), nts.clone()));
                }
            }
        }

        // Post-trim consolidation: merge singleton EW groups of the
        // same context into shared COMPUTE_DIRECT groups (2 EW slots),
        // only if the merged group stays within the port limit.
        {
            let ew_slots = 2usize;
            let ew_tpl_types = vec![NodeType::ElementWise, NodeType::ElementWise, NodeType::Meta];
            let singleton_ew: Vec<usize> = new_groups.iter().enumerate()
                .filter(|(_, (_, nids, tpl))| {
                    nids.len() == 1
                        && tpl[0] == NodeType::ElementWise
                })
                .map(|(gi, _)| gi)
                .collect();
            let mut by_ctx: HashMap<Option<usize>, Vec<usize>> = HashMap::new();
            for &gi in &singleton_ew {
                let c = nodes[new_groups[gi].1[0]].get_meta().context;
                by_ctx.entry(c).or_default().push(gi);
            }
            let mut absorbed: HashSet<usize> = HashSet::new();
            for (_, gis) in &by_ctx {
                for chunk in gis.chunks(ew_slots) {
                    if chunk.len() < 2 { continue; }
                    let host = chunk[0];
                    let candidate_nids: Vec<usize> = chunk.iter()
                        .map(|&gi| new_groups[gi].1[0])
                        .collect();
                    let (d_in, d_out) = subgroup_degree(
                        &candidate_nids, &ch_consumer, &ch_producer, nodes);
                    if d_in > port_limit || d_out > port_limit {
                        continue;
                    }
                    for &other in &chunk[1..] {
                        let nid = new_groups[other].1[0];
                        new_groups[host].1.push(nid);
                        absorbed.insert(other);
                    }
                    new_groups[host].0 = "COMPUTE_DIRECT".to_string();
                    new_groups[host].2 = ew_tpl_types.clone();
                }
            }
            if !absorbed.is_empty() {
                let n_before = new_groups.len();
                let mut remove_sorted: Vec<usize> = absorbed.into_iter().collect();
                remove_sorted.sort_unstable_by(|a, b| b.cmp(a));
                for gi in remove_sorted {
                    new_groups.remove(gi);
                }
                println!("  Post-trim EW consolidation: {} → {} groups",
                    n_before, new_groups.len());
            }
        }

        groups = new_groups;
    }
}

/// Run the packing pass on a prepared graph.
/// Returns the (possibly modified) nodes and the packed groups.
pub fn run_packing(nodes: NodeVec, csv_filename: &str) -> (NodeVec, PackedGroups) {
```

Note: the `HashMap`/`HashSet` uses inside the moved helpers are written as function-local `use std::collections::{HashMap, HashSet};` (added at the top of `group_degrees`, `repair_meta_singletons`, and `ensure_port_safe`) rather than a file-level import, matching this file's existing convention of local imports per function. `dam::channel::ChannelID` is referenced by its full path (`dam::channel::ChannelID`) inline rather than imported, since this file doesn't import it at the top level (unlike `pb_pnr.rs`, which does) — this avoids adding a new top-level `use` for something only these functions need.

- [ ] **Step 3: Move the existing unit test into `simple_step_perf_parser.rs`'s test module**

Find this exact text in `src/simple_step_perf_parser.rs` (the start of its `#[cfg(test)] mod test` block):

```rust
#[cfg(test)]
mod test {
    use std::fs;

    use prost::Message;

    use super::*;
```

Replace it with (adds the moved test right after the existing imports; nothing else in this block changes):

```rust
#[cfg(test)]
mod test {
    use std::fs;

    use prost::Message;

    use super::*;

    #[test]
    fn ensure_port_safe_repairs_adjacent_meta_singletons_into_host_group() {
        use crate::hwsim::graph::{
            nodes,
            tile::SymTileDim,
        };

        let in_ch = dam::channel::ChannelID::new();
        let buf_to_rot = dam::channel::ChannelID::new();
        let rot_to_promote_0 = dam::channel::ChannelID::new();
        let rot_to_promote_1 = dam::channel::ChannelID::new();
        let out_ch = dam::channel::ChannelID::new();

        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];

        let mut buf = nodes::Bufferize::new_with_tile_size(in_ch, buf_to_rot, 0, tile.clone());
        buf.meta.context = Some(0);

        let mut rotate = nodes::Rotate::new_with_tile_size(
            buf_to_rot,
            vec![rot_to_promote_0, rot_to_promote_1],
            None,
            tile.clone(),
        );
        rotate.meta.context = Some(0);

        let mut promote = nodes::PromoteOuter::new_with_tile_size(
            vec![rot_to_promote_0, rot_to_promote_1],
            out_ch,
            tile.clone(),
        );
        promote.meta.context = Some(0);

        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(buf),
            Box::new(rotate),
            Box::new(promote),
        ];

        let pmu_meta_wrapper_types = vec![
            NodeType::PMU,
            NodeType::Meta,
            NodeType::Meta,
            NodeType::Meta,
            NodeType::ElementWise,
        ];

        let groups = vec![
            ("PMU_3META_COMPUTE".to_string(), vec![0], pmu_meta_wrapper_types.clone()),
            ("PMU_3META_COMPUTE".to_string(), vec![1], pmu_meta_wrapper_types.clone()),
            ("PMU_3META_COMPUTE".to_string(), vec![2], pmu_meta_wrapper_types),
        ];

        let repaired = ensure_port_safe(&nodes, groups);

        assert_eq!(repaired.len(), 1, "expected adjacent Meta singletons to merge into the PMU host");
        assert_eq!(repaired[0].1, vec![0, 1, 2]);
    }
```

Note: `dam::channel::ChannelID::new()` is spelled with its full path here (the original test used a bare `ChannelID` brought in by a module-level `use dam::channel::ChannelID;` that doesn't exist in `simple_step_perf_parser.rs`'s test module) — this keeps the moved test self-contained without adding a new top-level import.

- [ ] **Step 4: Delete the private copy (and its test) from `pb_pnr.rs`**

Delete lines 26 through 611 of `src/pb_pnr.rs` (the `// ========================== Port-safe group splitting ================` header comment, the `use crate::hwsim::passes::nodetype::NodeType;` / `use crate::hwsim::passes::packed_packing::node_to_nodetype;` / `use crate::hwsim::passes::{port_assignment, prepack_df_sim};` / `use dam::channel::ChannelID;` / `use dam::simulation::ProgramBuilder;` import lines, the `const MAX_PORTS: u32 = 4;` line, the `build_indexed_dot` helper, and everything through the closing brace of `ensure_port_safe_repairs_adjacent_meta_singletons_into_host_group` at line 611) — i.e. everything between the `mod test` import block (lines 1-24) and the `// ========================== Pre-downtile graph info ==================` comment that currently starts at line 613.

Wait — `build_indexed_dot` (originally lines 36-86) is NOT part of what's being promoted; it's an unrelated DOT-visualization helper. Check whether anything in `pb_pnr.rs` outside lines 26-611 calls `build_indexed_dot` before deleting it:

Run: `grep -n "build_indexed_dot" src/pb_pnr.rs`

Expected: only its own definition (originally around line 42) and no other call sites (a plain grep across the codebase earlier turned up nothing outside `pb_pnr.rs` itself). If a call site does turn up elsewhere in `pb_pnr.rs`, keep `build_indexed_dot`'s definition in place and only delete the `ensure_port_safe`-related block (the `// ====== Port-safe group splitting ======` header through the end of `ensure_port_safe_repairs_adjacent_meta_singletons_into_host_group`, i.e. original lines 26-34 and 88-611, preserving `build_indexed_dot` at its original spot).

Then, in the remaining `use crate::hwsim::{ ... passes::{ ... } };` and `use crate::simple_step_perf_parser::{ ... };` import blocks at the top of `pb_pnr.rs` (lines 1-24), add the shared import. Find:

```rust
    use crate::simple_step_perf_parser::{
        load_graph_before_downtile_with_options, load_graph_before_downtile_with_groups_and_options,
        GraphLoadOptions, LinearLoadShapeOverride,
        run_bluespec_codegen, run_packing,
        run_placement_with_fabric, write_packing_dot, write_packing_summary,
    };
```

Replace with:

```rust
    use crate::simple_step_perf_parser::{
        ensure_port_safe, load_graph_before_downtile_with_options, load_graph_before_downtile_with_groups_and_options,
        GraphLoadOptions, LinearLoadShapeOverride,
        run_bluespec_codegen, run_packing,
        run_placement_with_fabric, write_packing_dot, write_packing_summary,
    };
```

- [ ] **Step 5: Delete the private copy from `bin/pnr.rs` and fix imports**

Delete `fn ensure_port_safe(...) { ... }` (originally lines 37-173 of `src/bin/pnr.rs`, i.e. everything from `fn ensure_port_safe(` through its closing `}` immediately before `fn build_fabric`).

Delete the now-unused `const MAX_PORTS: u32 = 4;` line (originally line 35) — check first that nothing else in `bin/pnr.rs` still references `MAX_PORTS`:

Run: `grep -n "MAX_PORTS" src/bin/pnr.rs`

Expected after the deletion above: no matches remain (the only other historical uses were inside the now-deleted `ensure_port_safe`).

Update the imports at the top of `src/bin/pnr.rs`. Find:

```rust
use hwsim::hwsim::passes::{
    broadcast_to_tree::BroadcastToTreePass,
    downtiler::Downtiler,
    eager_merge_to_tree::EagerMergeToTreePass,
    exp_silu_pass::SiluToExpPass,
    exp_taylor_pass::ExpToTaylorPass,
    nodetype::NodeType,
    packed_packing::node_to_nodetype,
    partition_to_tree::PartitionToTreePass,
    placer::{self, CgraFabric, TileType},
    port_assignment,
    reassemble_to_tree::ReassembleToTreePass,
};
use hwsim::simple_step_perf_parser::{
    load_graph_before_downtile_with_options, GraphLoadOptions, PackedGroups,
    run_bluespec_codegen, run_packing, run_placement_with_fabric,
    write_packing_dot, write_packing_summary,
};
```

Replace with:

```rust
use hwsim::hwsim::passes::{
    broadcast_to_tree::BroadcastToTreePass,
    downtiler::Downtiler,
    eager_merge_to_tree::EagerMergeToTreePass,
    exp_silu_pass::SiluToExpPass,
    exp_taylor_pass::ExpToTaylorPass,
    partition_to_tree::PartitionToTreePass,
    placer::{self, CgraFabric, TileType},
    reassemble_to_tree::ReassembleToTreePass,
};
use hwsim::simple_step_perf_parser::{
    ensure_port_safe, load_graph_before_downtile_with_options, GraphLoadOptions, PackedGroups,
    run_bluespec_codegen, run_packing, run_placement_with_fabric,
    write_packing_dot, write_packing_summary,
};
```

(`nodetype::NodeType`, `packed_packing::node_to_nodetype`, and `port_assignment` are dropped — they were only used inside the now-deleted local `ensure_port_safe`; `PackedGroups` in the second import stays for the `ensure_port_safe(nodes, packed_groups: PackedGroups)` call site, which still compiles since `PackedGroups` is an alias for the exact tuple type the promoted function's signature spells out.)

- [ ] **Step 6: Build and test**

Run: `cargo build --lib -p hwsim && cargo build --bin pnr -p hwsim`
Expected: both succeed with no errors (warnings about anything unrelated are fine; there should be no "unused import" or "cannot find function" warnings/errors tied to this change).

Run: `cargo test -p hwsim --lib ensure_port_safe_repairs_adjacent_meta_singletons_into_host_group`
Expected: `test simple_step_perf_parser::test::ensure_port_safe_repairs_adjacent_meta_singletons_into_host_group ... ok` (1 passed; 0 failed).

- [ ] **Step 7: Commit**

```bash
cd /Users/konstantinhossfeld/git/kunle/elasticy-rebuttal/hwsim
git add src/simple_step_perf_parser.rs src/pb_pnr.rs src/bin/pnr.rs
git commit -m "$(cat <<'EOF'
Promote ensure_port_safe to a shared public function

bin/pnr.rs and pb_pnr.rs's test module each had their own copy of this
function; pb_pnr.rs's (with meta-singleton repair + post-trim EW
consolidation) is the more capable one. Move it to
simple_step_perf_parser.rs so both — and the upcoming Gina pnr-codegen
test — share one implementation.
EOF
)"
```

---

### Task 2: Promote `build_fabric` to a shared public function

**Files:**
- Modify: `src/simple_step_perf_parser.rs` (insert new code right after the `ensure_port_safe` block added in Task 1, before `pub fn run_packing`)
- Modify: `src/pb_pnr.rs` (delete the private copy at its `fn build_fabric` definition; extend the existing shared import)
- Modify: `src/bin/pnr.rs` (delete the private copy; extend the existing shared import)
- Test: a quick manual sanity check (this function has no dedicated unit test in either source; Task 3's end-to-end test is the first real exercise of it going forward, in addition to the ~9 existing `pb_pnr.rs` tests that already call it)

**Interfaces:**
- Produces: `pub fn build_fabric(demand: &std::collections::HashMap<crate::hwsim::passes::placer::TileType, usize>) -> crate::hwsim::passes::placer::CgraFabric` in `crate::simple_step_perf_parser`.
- Consumes (from Task 1): nothing directly, but is inserted adjacent to `ensure_port_safe` since both sit between packing and placement in the pipeline.

- [ ] **Step 1: Confirm pb_pnr.rs's copy is still what was verified**

Run: `grep -n "fn build_fabric" src/pb_pnr.rs`

Expected: one match. Read `src/pb_pnr.rs` at that line, `+68` lines, and confirm it is functionally identical to the version below (a prior investigation found the only difference to be `{}×{}` vs `{}x{}` — a Unicode multiplication sign vs. ASCII `x` — in the log string; everything else, including the `fits()` sizing logic and grid construction, is byte-for-byte identical). If a real logic difference has appeared since, stop and re-evaluate which version to promote before continuing.

- [ ] **Step 2: Insert the promoted function into `simple_step_perf_parser.rs`**

Find this exact text (the end of the `ensure_port_safe` block added in Task 1, immediately followed by the `run_packing` doc comment):

```rust
        groups = new_groups;
    }
}

/// Run the packing pass on a prepared graph.
/// Returns the (possibly modified) nodes and the packed groups.
pub fn run_packing(nodes: NodeVec, csv_filename: &str) -> (NodeVec, PackedGroups) {
```

Replace with:

```rust
        groups = new_groups;
    }
}

use crate::hwsim::passes::placer::{CgraFabric, TileType};

/// Auto-size a CGRA fabric grid to fit at least `demand` tiles of each type,
/// using the same fixed row layout (IO top/bottom rows, alternating
/// MMU/PMU and PMU/CU row pairs) as the rest of hwsim's fabrics. Does not
/// account for context/phase sharing — every group in `demand` is assumed
/// to need its own dedicated tile, so this intentionally over-provisions
/// until phase-folding lands.
pub fn build_fabric(demand: &std::collections::HashMap<TileType, usize>) -> CgraFabric {
    use TileType::*;
    let sw = Reserved;

    let need = |t: TileType| *demand.get(&t).unwrap_or(&0);

    let fits = |nc: usize, nr: usize| -> bool {
        nc * nr >= need(CU)
            && nc * nr >= need(MMU)
            && nc * (2 * nr + 1) >= need(PMU) + need(MU)
            && 2 * nc + nr >= need(IO)
    };

    let mut n_cols = 4usize;
    let mut n_row_pairs = 4usize;
    while !fits(n_cols, n_row_pairs) {
        if n_row_pairs <= n_cols {
            n_row_pairs += 1;
        } else {
            n_cols += 1;
        }
    }

    let width = 1 + 2 * n_cols;

    let mut top_io = vec![sw; width];
    for c in 0..n_cols {
        top_io[1 + 2 * c] = IO;
    }

    let mut bot_io = vec![sw; width];
    for c in 0..n_cols {
        let base = 1 + 2 * c;
        bot_io[base] = IO;
        bot_io[base + 1] = PMU;
    }

    let mut grid = vec![top_io];
    for _ in 0..n_row_pairs {
        let mut row_a = vec![IO; width];
        for c in 0..n_cols {
            let base = 1 + 2 * c;
            row_a[base] = MMU;
            row_a[base + 1] = PMU;
        }
        let mut row_b = vec![sw; width];
        for c in 0..n_cols {
            let base = 1 + 2 * c;
            row_b[base] = PMU;
            row_b[base + 1] = CU;
        }
        grid.push(row_a);
        grid.push(row_b);
    }
    grid.push(bot_io);

    let fabric = CgraFabric::new(grid);
    let counts = fabric.type_counts();
    println!(
        "Auto-sized fabric: {}x{} — CU={}, MMU={}, PMU={}, MU={}, IO={}",
        fabric.rows(),
        fabric.cols(),
        counts.get(&CU).unwrap_or(&0),
        counts.get(&MMU).unwrap_or(&0),
        counts.get(&PMU).unwrap_or(&0),
        counts.get(&MU).unwrap_or(&0),
        counts.get(&IO).unwrap_or(&0),
    );
    fabric
}

/// Run the packing pass on a prepared graph.
/// Returns the (possibly modified) nodes and the packed groups.
pub fn run_packing(nodes: NodeVec, csv_filename: &str) -> (NodeVec, PackedGroups) {
```

- [ ] **Step 3: Delete the private copy from `pb_pnr.rs` and extend its import**

Delete `fn build_fabric(demand: &HashMap<TileType, usize>) -> CgraFabric { ... }` from `src/pb_pnr.rs` (found via the Step 1 grep above) in full, including its closing brace.

In the same import block edited in Task 1 Step 4, extend it further. Find:

```rust
    use crate::simple_step_perf_parser::{
        ensure_port_safe, load_graph_before_downtile_with_options, load_graph_before_downtile_with_groups_and_options,
        GraphLoadOptions, LinearLoadShapeOverride,
        run_bluespec_codegen, run_packing,
        run_placement_with_fabric, write_packing_dot, write_packing_summary,
    };
```

Replace with:

```rust
    use crate::simple_step_perf_parser::{
        build_fabric, ensure_port_safe, load_graph_before_downtile_with_options, load_graph_before_downtile_with_groups_and_options,
        GraphLoadOptions, LinearLoadShapeOverride,
        run_bluespec_codegen, run_packing,
        run_placement_with_fabric, write_packing_dot, write_packing_summary,
    };
```

- [ ] **Step 4: Delete the private copy from `bin/pnr.rs` and extend its import**

Delete `fn build_fabric(demand: &HashMap<TileType, usize>) -> CgraFabric { ... }` from `src/bin/pnr.rs` (originally lines 175-244) in full.

Find:

```rust
use hwsim::simple_step_perf_parser::{
    ensure_port_safe, load_graph_before_downtile_with_options, GraphLoadOptions, PackedGroups,
    run_bluespec_codegen, run_packing, run_placement_with_fabric,
    write_packing_dot, write_packing_summary,
};
```

Replace with:

```rust
use hwsim::simple_step_perf_parser::{
    build_fabric, ensure_port_safe, load_graph_before_downtile_with_options, GraphLoadOptions, PackedGroups,
    run_bluespec_codegen, run_packing, run_placement_with_fabric,
    write_packing_dot, write_packing_summary,
};
```

`std::collections::HashMap` stays imported/used in `bin/pnr.rs` regardless (it's still used directly in `run_pipeline`'s own `demand` computation), so no other import changes are needed there.

- [ ] **Step 5: Build and run the existing pb_pnr.rs test suite smoke check**

Run: `cargo build --lib -p hwsim && cargo build --bin pnr -p hwsim`
Expected: both succeed with no errors.

Run: `cargo test -p hwsim --lib pb_pnr::test::attention_layernorm_p1 -- --ignored`
Expected: this pre-existing test (which calls `run_pb_pnr`, which calls the now-shared `build_fabric`/`ensure_port_safe`) still passes, confirming the promotion didn't change behavior. (This test may take a while due to placement annealing — that's expected and pre-existing, not a regression.)

- [ ] **Step 6: Commit**

```bash
cd /Users/konstantinhossfeld/git/kunle/elasticy-rebuttal/hwsim
git add src/simple_step_perf_parser.rs src/pb_pnr.rs src/bin/pnr.rs
git commit -m "$(cat <<'EOF'
Promote build_fabric to a shared public function

Identical logic existed independently in bin/pnr.rs and pb_pnr.rs's
test module (only a cosmetic difference in a log string). Move it to
simple_step_perf_parser.rs alongside ensure_port_safe.
EOF
)"
```

---

### Task 3: Add the Gina pnr-codegen test

**Files:**
- Modify: `src/test/parse_updated_graphs_from_gina.rs` (extend imports; add `pnr_codegen_example_pb` + one `#[test]`)
- Test: the new `#[ignore]`d test itself

**Interfaces:**
- Consumes: `ensure_port_safe`, `build_fabric` (from Task 1/2), plus the already-public `run_packing`, `run_placement_with_fabric`, `run_bluespec_codegen`, `load_graph_before_downtile` (all in `crate::simple_step_perf_parser`); `PushTranspose::push_transpose`, `Downtiler::downtile`, `SiluToExpPass::run`, `ExpToTaylorPass::run`, `PartitionToTreePass::run`, `ReassembleToTreePass::run`, `EagerMergeToTreePass::run`, `BroadcastToTreePass::run`, `placer::extract_problem`, `placer::TileType` (all in `crate::hwsim::passes`).
- Produces: nothing consumed by later tasks (this is the last task).

- [ ] **Step 1: Extend the imports at the top of `parse_updated_graphs_from_gina.rs`**

Find:

```rust
	use dam::simulation::ProgramBuilder;

	use crate::hwsim::dot::graph_dot::DotGenerator;
	use crate::hwsim::passes::{
		downtiler::Downtiler,
		prepack_df_sim::{attach_prepack_df_simulation, run_prepack_df_simulation, PrepackDfSimConfig},
		push_transpose::PushTranspose,
	};
	use crate::simple_step_perf_parser::load_graph_before_downtile;
```

Replace with:

```rust
	use dam::simulation::ProgramBuilder;

	use crate::hwsim::dot::graph_dot::DotGenerator;
	use crate::hwsim::passes::{
		broadcast_to_tree::BroadcastToTreePass,
		downtiler::Downtiler,
		eager_merge_to_tree::EagerMergeToTreePass,
		exp_silu_pass::SiluToExpPass,
		exp_taylor_pass::ExpToTaylorPass,
		partition_to_tree::PartitionToTreePass,
		placer::{self, TileType},
		prepack_df_sim::{attach_prepack_df_simulation, run_prepack_df_simulation, PrepackDfSimConfig},
		push_transpose::PushTranspose,
		reassemble_to_tree::ReassembleToTreePass,
	};
	use crate::simple_step_perf_parser::{
		build_fabric, ensure_port_safe, load_graph_before_downtile, run_bluespec_codegen,
		run_packing, run_placement_with_fabric,
	};
```

- [ ] **Step 2: Add `pnr_codegen_example_pb` and the new test**

Find the end of the file (the closing braces of `push_transpose_rewrites_matmul_and_flips_address_readers` and the enclosing `mod parse_updated_graphs_from_gina`):

```rust
		assert!(
			exercised_a_flip,
			"none of the Gina examples contained a non-transposed matmul; nothing exercised the push_transpose flip"
		);
	}
}
```

Replace with:

```rust
		assert!(
			exercised_a_flip,
			"none of the Gina examples contained a non-transposed matmul; nothing exercised the push_transpose flip"
		);
	}

	/// Run one Gina `.pb` example all the way through the real pb_pnr flow
	/// (packing, port-safety, placement, Bluespec codegen), stopping once
	/// `PackedConfigs.bsv` is written. Mirrors `bin/pnr.rs`'s `run_pipeline`
	/// and `pb_pnr.rs`'s `run_pb_pnr_with_options`, with two differences:
	/// Gina's `PushTranspose` fixup runs before downtiling (Gina can still
	/// emit non-transposed matmuls, which `Downtiler` panics on), and the
	/// fabric is deliberately unfolded (one physical tile per packed group,
	/// no context/phase sharing) since phase-folding is future work — see
	/// docs/superpowers/specs/2026-07-08-gina-pnr-codegen-design.md.
	fn pnr_codegen_example_pb(pb_path: &str) {
		let pb_path_buf = PathBuf::from(pb_path);
		let stem = pb_path_buf
			.file_stem()
			.and_then(|s| s.to_str())
			.unwrap_or("example");
		let parent = pb_path_buf.parent().unwrap_or_else(|| std::path::Path::new("."));
		let out_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
			.join("target")
			.join("parse_updated_graphs_from_gina")
			.join(parent.file_name().and_then(|s| s.to_str()).unwrap_or("example"))
			.join(stem);
		fs::create_dir_all(&out_dir)
			.unwrap_or_else(|e| panic!("failed to create output directory {}: {}", out_dir.display(), e));
		let output_name = out_dir.to_string_lossy().into_owned();

		let hardware_tile_size = 16;
		let par_factor = 1;

		// load -> PushTranspose (Gina fixup) -> downtile, matching parse_downtile_dfsim_and_emit_viz
		let nodes = load_graph_before_downtile(pb_path);
		let nodes = PushTranspose::push_transpose(nodes);
		let mut graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
		println!("Post-downtile: {} nodes", graph.len());

		// cleanup / tree passes, matching bin/pnr.rs's run_pipeline
		graph = SiluToExpPass::run(graph);
		graph = ExpToTaylorPass::run(graph);
		let max_fan = 3;
		graph = PartitionToTreePass::run(graph, max_fan);
		graph = ReassembleToTreePass::run(graph, max_fan);
		graph = EagerMergeToTreePass::run(graph, 2);
		graph = BroadcastToTreePass::run(graph, max_fan);
		println!("Post-passes: {} nodes", graph.len());

		// pack, then make the packing port-safe
		let (nodes, packed_groups) = run_packing(graph, "packing_sweep_results_multi_detailed.csv");
		let n_packed = packed_groups.len();
		let safe_packed = ensure_port_safe(&nodes, packed_groups);
		println!(
			"Groups after port-safe splitting: {} (was {})",
			safe_packed.len(),
			n_packed
		);

		// fabric: unfolded (one tile per group) until phase-folding lands, then
		// print demand-vs-capacity utilization per tile type
		let (groups, _) = placer::extract_problem(&nodes, &safe_packed);
		let mut demand: HashMap<TileType, usize> = HashMap::new();
		for g in &groups {
			*demand.entry(g.tile_type).or_insert(0) += 1;
		}
		let fabric = build_fabric(&demand);
		let capacity = fabric.type_counts();
		println!("=== Tile utilization ({} groups) ===", groups.len());
		for (ty, &need) in &demand {
			let have = capacity.get(ty).copied().unwrap_or(0);
			println!(
				"  {:?}: {}/{} tiles ({:.0}%)",
				ty,
				need,
				have,
				100.0 * need as f64 / have as f64
			);
		}

		// place
		let placement = run_placement_with_fabric(&output_name, &nodes, &safe_packed, Some(fabric));

		// codegen — not wrapped in catch_unwind: unlike bin/pnr.rs and
		// run_pb_pnr_with_options (which run codegen best-effort across many
		// graphs in one sweep), this test's entire point is verifying codegen
		// succeeds, so a codegen panic should fail the test directly.
		run_bluespec_codegen(
			&output_name,
			hardware_tile_size,
			&nodes,
			&safe_packed,
			Some(&placement.state.pos),
		);

		let bsv_path = out_dir.join("PackedConfigs.bsv");
		assert!(
			bsv_path.exists(),
			"expected {} to exist after run_bluespec_codegen",
			bsv_path.display()
		);
		let contents = fs::read_to_string(&bsv_path)
			.unwrap_or_else(|e| panic!("failed to read {}: {}", bsv_path.display(), e));
		assert!(
			contents.contains("package PackedConfigs;"),
			"{} does not look like generated BSV (missing 'package PackedConfigs;')",
			bsv_path.display()
		);
		println!("Wrote {}", bsv_path.display());
	}

	#[test]
	#[ignore]
	fn parse_pnr_codegen_full_decode_stitched_tile_d_32() {
		pnr_codegen_example_pb("../examples/full_decode_stitched/tile_d_32/full_decoder_tile_d_32.pb");
	}
}
```

Note: `HashMap` here resolves to `std::collections::HashMap` via the crate's 2018+ edition prelude-free lookup — since this file has no existing top-level `use std::collections::HashMap;`, add one. Find:

```rust
mod parse_updated_graphs_from_gina {
	use std::{env, fs, path::PathBuf, process::Command};
```

Replace with:

```rust
mod parse_updated_graphs_from_gina {
	use std::{collections::HashMap, env, fs, path::PathBuf, process::Command};
```

- [ ] **Step 3: Build**

Run: `cargo build --lib -p hwsim`
Expected: succeeds with no errors.

- [ ] **Step 4: Run the new test and verify it fails for the right reason before real work exists — actually, run it directly since the pipeline is fully implemented**

Since this task writes the complete pipeline in one step (an end-to-end integration test isn't meaningfully splittable into red/green sub-steps — there's no smaller unit to assert against until the whole chain runs), go straight to running it for real:

Run: `cargo test -p hwsim --lib -- --ignored --exact parse_updated_graphs_from_gina::parse_updated_graphs_from_gina::parse_pnr_codegen_full_decode_stitched_tile_d_32 --nocapture`

Expected: `test parse_updated_graphs_from_gina::parse_updated_graphs_from_gina::parse_pnr_codegen_full_decode_stitched_tile_d_32 ... ok` (1 passed; 0 failed), with `=== Tile utilization ===` lines and `Wrote .../PackedConfigs.bsv` printed among the output. This may take a while (placement annealing runs up to 300 seconds).

If it fails instead:
- A panic inside `Downtiler::downtile` mentioning `Matmul` means `PushTranspose` didn't fully normalize this example — re-check against `push_transpose_rewrites_matmul_and_flips_address_readers`'s existing coverage of this same `.pb` path.
- A panic inside `run_placement_with_fabric` about a tile type not having enough capacity means `build_fabric`'s unfolded sizing still doesn't fit this graph — per the spec, the intended escape hatch for this (documented, not yet needed unless this happens) is to catch that panic and call `run_bluespec_codegen` with `placement: None` instead of `Some(&placement.state.pos)` (codegen supports this and emits `tagged Invalid` for every group). Only add that fallback if this test actually hits the problem — don't add it speculatively.
- A panic inside `run_bluespec_codegen` (e.g. an op with no BSV template yet) is a real finding — report it rather than working around it, since the goal of this task is to discover exactly this kind of gap.

- [ ] **Step 5: Verify the output file directly**

Run: `ls -la target/parse_updated_graphs_from_gina/tile_d_32/full_decoder_tile_d_32/PackedConfigs.bsv && head -20 target/parse_updated_graphs_from_gina/tile_d_32/full_decoder_tile_d_32/PackedConfigs.bsv`

Expected: the file exists, is non-trivial in size, and its head shows valid-looking BSV starting with `package PackedConfigs;`.

- [ ] **Step 6: Commit**

```bash
cd /Users/konstantinhossfeld/git/kunle/elasticy-rebuttal/hwsim
git add src/test/parse_updated_graphs_from_gina.rs
git commit -m "$(cat <<'EOF'
Run one Gina example through packing/placement/codegen to PackedConfigs.bsv

Adds pnr_codegen_example_pb, mirroring bin/pnr.rs's run_pipeline and
pb_pnr.rs's run_pb_pnr_with_options but with Gina's PushTranspose fixup
before downtiling. Uses an unfolded (one-tile-per-group) fabric since
phase-folding is future work. First example: full_decode_stitched/tile_d_32.
EOF
)"
```

---

## Self-Review Notes

- **Spec coverage:** Task 1+2 cover "Promote two helpers to shared, public functions" and the `bin/pnr.rs` switch-over. Task 3 covers the new test entry point, the utilization reporting addendum, and the single `full_decode_stitched/tile_d_32` example. The spec's originally-proposed `catch_unwind`-around-placement fallback was deliberately dropped in Task 3 (see the inline note in Step 2) after discovering both existing reference implementations (`bin/pnr.rs`, `pb_pnr.rs`'s `run_pb_pnr_with_options`) only wrap *codegen* in `catch_unwind`, not placement — matching that convention is simpler and gives a clearer test failure if the unfolded fabric doesn't fit. The spec doc should be amended to match before/after this plan is executed (one-line edit to its "Error handling" section); not blocking implementation.
- **Placeholder scan:** no TBD/TODO; the one conditional escape hatch (Task 3 Step 4's troubleshooting note) is intentionally not pre-implemented per YAGNI — it names the exact code change to make only if needed, not a vague "handle errors" instruction.
- **Type consistency:** `ensure_port_safe`'s signature and `build_fabric`'s signature are used identically in Task 3 as defined in Task 1/2. `PackedGroups`/`NodeVec` aliases vs. spelled-out tuple types are intentionally kept as spelled-out tuples throughout the moved code (matching the original, to keep the move behavior-neutral) while Task 3's new code and `bin/pnr.rs`'s pre-existing code keep using their own established styles.

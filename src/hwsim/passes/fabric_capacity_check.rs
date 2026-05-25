//! Pre-packing fabric-capacity sanity check (template-decomposition model).
//!
//! Each tile in the fabric is **not** a single-operator slot; it can host
//! several sub-operators according to the packing template the placer
//! picks for it. For example an `IO_2META` template puts `1 IO + 2 Meta`
//! on a single IO tile, and `MATMUL_2PRE_1POST` puts
//! `1 Matmul + 1 EW + 3 Meta` on a single MMU tile.
//!
//! ## Template source
//!
//! The set of templates considered is **whatever the packer would use for
//! this run**: [`resolve_packing_templates`] mirrors
//! [`packed_packing::rescore_and_display`] — it loads the winning row of
//! `packing_sweep_results_multi_detailed.csv`, maps known template names,
//! synthesises any missing names via [`packed_packing::build_template_by_name`],
//! honours `POLICY:` rows by routing them through
//! [`packed_packing::generate_templates_with_limits`], and finally
//! auto-fills missing per-graph-NodeType starts from the global template
//! generator.
//!
//! If the CSV is missing the check falls back to
//! `generate_templates_with_limits(TemplateLimits::default())` — the same
//! policy a no-CSV packer run would pick. The set used is recorded in
//! [`FabricCapacityReport::selected_template_names`] so every capacity
//! number is traceable back to its template.
//!
//! ## What the check does
//!
//! 1. **Decompose tiles** via [`tile_compositions`]: for each
//!    [`TileType`], take the max of each [`NodeType`] count across all
//!    selected templates targeting that tile type. This is the most one
//!    tile can host of each sub-op class (using the best template for it).
//!
//! 2. **Sum across the fabric** via [`fabric_operator_capacity`] —
//!    e.g. `capacity[Meta] = sum_{T} #tiles_of_T * inner_max_meta[T]`.
//!
//! 3. **Program demand** (per phase, via
//!    [`packed_packing::node_to_nodetype`]) with **cross-phase carryover**:
//!    a node feeding a consumer in another phase counts against *both*
//!    phases (mirrors the placer's `detect_cross_context_blocking`
//!    accounting).
//!
//! 4. **Compare** per [`NodeType`]: `demand[phase][nt] ≤ capacity[nt]`.
//!
//! ## Why it's an upper bound (and the right conservatism direction)
//!
//! Each tile can run **one** template at a time, so the per-class
//! capacities are not simultaneously achievable (you cannot get every
//! CU's `max Meta` *and* every CU's `max EW` because each CU picks one
//! template). The check therefore reports the loosest "definitely fits
//! if true" answer; failing this check means the graph **cannot** fit
//! regardless of how packing is done.

use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;

use crate::hwsim::graph::nodes::{MatmulT, Node, SystolicArray};
use crate::hwsim::passes::nodetype::NodeType;
use crate::hwsim::passes::packed_packing::{
    build_template_by_name, generate_all_template_variants, generate_templates_with_limits,
    node_to_nodetype, rescore_from_csv, GroupTemplate, TemplateLimits,
};
use crate::hwsim::passes::placer::{node_type_to_tile_type, CgraFabric, TileType};
use crate::phased_pnr::PhaseSpec;

/// Default packing CSV the production pipeline writes / reads.
/// Kept in sync with all `run_packing(..., "packing_sweep_results_multi_detailed.csv")`
/// call sites.
pub const DEFAULT_PACKING_CSV: &str = "packing_sweep_results_multi_detailed.csv";

// ---------------------------------------------------------------------------
// CSV-DRIVEN TEMPLATE RESOLUTION  (mirrors packed_packing::rescore_and_display)
// ---------------------------------------------------------------------------

/// Resolve the packing-template set the placer would actually use for this
/// graph, using the same logic as
/// [`packed_packing::rescore_and_display`]:
///
/// 1. Read `csv_path` via [`rescore_from_csv`]. If the CSV is missing,
///    return `generate_templates_with_limits(TemplateLimits::default())`
///    and emit a warning to stderr — that matches what a no-CSV packer
///    invocation would use.
/// 2. Pick the lowest-score (best) row and walk its template names:
///    known → cloned, unknown → built via [`build_template_by_name`],
///    `POLICY:...` → full library via
///    [`generate_templates_with_limits`].
/// 3. Auto-fill missing per-graph-NodeType starts (smallest template
///    matching the missing NodeType) from
///    [`generate_all_template_variants`].
pub fn resolve_packing_templates(
    nodes: &[Box<dyn Node>],
    csv_path: &str,
) -> Vec<GroupTemplate> {
    let results = match rescore_from_csv(csv_path) {
        Ok(r) if !r.is_empty() => r,
        Ok(_) => {
            eprintln!(
                "FabricCapacityCheck: '{csv_path}' is empty; \
                 falling back to TemplateLimits::default()."
            );
            return generate_templates_with_limits(TemplateLimits::default());
        }
        Err(e) => {
            eprintln!(
                "FabricCapacityCheck: cannot read '{csv_path}' ({e}); \
                 falling back to TemplateLimits::default()."
            );
            return generate_templates_with_limits(TemplateLimits::default());
        }
    };

    let mut sorted = results;
    sorted.sort_by(|a, b| a.1.score().partial_cmp(&b.1.score()).unwrap());
    let (winning_names, _) = &sorted[0];

    let mut global_map: HashMap<String, GroupTemplate> = HashMap::new();
    for t in generate_all_template_variants() {
        global_map.insert(t.name.clone(), t);
    }

    let mut selected: Vec<GroupTemplate> = Vec::new();
    for n in winning_names {
        if let Some(t) = global_map.get(n) {
            selected.push(t.clone());
        } else if let Some(t) = build_template_by_name(n) {
            global_map.insert(t.name.clone(), t.clone());
            selected.push(t);
        } else if n.starts_with("POLICY:") {
            let mut lim = TemplateLimits::default();
            for part in n.trim_start_matches("POLICY:").split(',') {
                let mut it = part.split('=');
                let k = it.next().unwrap_or("");
                let v = it.next().unwrap_or("");
                match k {
                    "pmuM" => lim.pmu_meta_max = v.parse().unwrap_or(lim.pmu_meta_max),
                    "pmuC" => {
                        lim.pmu_add_compute =
                            v.parse::<u32>().unwrap_or(lim.pmu_add_compute as u32) != 0
                    }
                    "ioM" => lim.io_meta_max = v.parse().unwrap_or(lim.io_meta_max),
                    "cuM" => lim.compute_meta_max = v.parse().unwrap_or(lim.compute_meta_max),
                    "mmPre" => {
                        lim.matmul_pre_meta_max =
                            v.parse().unwrap_or(lim.matmul_pre_meta_max)
                    }
                    "mmPost" => {
                        lim.matmul_post_meta_max =
                            v.parse().unwrap_or(lim.matmul_post_meta_max)
                    }
                    _ => {}
                }
            }
            return generate_templates_with_limits(lim);
        } else {
            eprintln!(
                "FabricCapacityCheck: CSV references unknown template '{n}', skipping."
            );
        }
    }

    let graph_nts: HashSet<NodeType> = nodes.iter().map(|n| node_to_nodetype(n)).collect();
    let mut have_starts: HashSet<NodeType> = HashSet::new();
    for t in &selected {
        if let Some(&h) = t.types.first() {
            have_starts.insert(h);
        }
    }
    for nt in graph_nts {
        if have_starts.contains(&nt) || nt == NodeType::Meta {
            continue;
        }
        let mut best: Option<GroupTemplate> = None;
        for t in global_map.values() {
            if t.types.first().copied() == Some(nt) {
                let take = match &best {
                    Some(b) => t.types.len() < b.types.len(),
                    None => true,
                };
                if take {
                    best = Some(t.clone());
                }
            }
        }
        if let Some(b) = best {
            have_starts.insert(nt);
            selected.push(b);
        } else {
            eprintln!(
                "FabricCapacityCheck: no template starts with {nt:?}; \
                 graph contains nodes of this type but the resolved \
                 set cannot host them."
            );
        }
    }

    selected
}

// ---------------------------------------------------------------------------
// TEMPLATE -> TILE COMPOSITION
// ---------------------------------------------------------------------------

/// Per-tile composition: for each [`TileType`] T and each [`NodeType`] nt,
/// the max number of sub-ops of `nt` the best template (from
/// `templates`) for T can host on **one** tile of that type. `Reserved`
/// and `MU` are absent unless `templates` actually target them.
pub fn tile_compositions(
    templates: &[GroupTemplate],
) -> HashMap<TileType, HashMap<NodeType, usize>> {
    let mut out: HashMap<TileType, HashMap<NodeType, usize>> = HashMap::new();
    for tpl in templates {
        let tt = node_type_to_tile_type(&tpl.types);
        let bucket = out.entry(tt).or_default();
        let counts = count_node_types(tpl);
        for (nt, c) in counts {
            let slot = bucket.entry(nt).or_insert(0);
            if c > *slot {
                *slot = c;
            }
        }
    }
    out
}

/// For each (TileType, NodeType), the *name of the template* whose
/// per-tile count is the maximum used by [`tile_compositions`]. Used to
/// annotate the printed report ("MMU: Meta=3 via MATMUL_2PRE_1POST").
pub fn tile_composition_sources(
    templates: &[GroupTemplate],
) -> HashMap<(TileType, NodeType), String> {
    let mut out: HashMap<(TileType, NodeType), (usize, String)> = HashMap::new();
    for tpl in templates {
        let tt = node_type_to_tile_type(&tpl.types);
        let counts = count_node_types(tpl);
        for (nt, c) in counts {
            let entry = out.entry((tt, nt)).or_insert((0, String::new()));
            if c > entry.0 {
                *entry = (c, tpl.name.clone());
            }
        }
    }
    out.into_iter().map(|(k, (_, name))| (k, name)).collect()
}

fn count_node_types(tpl: &GroupTemplate) -> HashMap<NodeType, usize> {
    let mut m: HashMap<NodeType, usize> = HashMap::new();
    for &nt in &tpl.types {
        *m.entry(nt).or_insert(0) += 1;
    }
    m
}

/// Total per-NodeType capacity the fabric can host, summed across tiles
/// using each tile's best-case template from `templates`. **Upper bound** —
/// not all classes can be maxed simultaneously.
pub fn fabric_operator_capacity(
    fabric: &CgraFabric,
    templates: &[GroupTemplate],
) -> HashMap<NodeType, usize> {
    let comp = tile_compositions(templates);
    let counts = fabric.type_counts();
    let mut cap: HashMap<NodeType, usize> = HashMap::new();
    for (tt, n_tiles) in counts {
        let Some(inner) = comp.get(&tt) else { continue };
        for (&nt, &per_tile) in inner {
            *cap.entry(nt).or_insert(0) += per_tile * n_tiles;
        }
    }
    cap
}

// ---------------------------------------------------------------------------
// REPORT STRUCTS
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Default)]
pub struct PhaseDemand {
    pub phase_idx: usize,
    pub phase_name: String,
    pub demand: HashMap<NodeType, usize>,
}

impl PhaseDemand {
    pub fn get(&self, nt: NodeType) -> usize {
        self.demand.get(&nt).copied().unwrap_or(0)
    }
}

#[derive(Debug, Clone)]
pub struct Shortage {
    pub phase_idx: usize,
    pub node_type: NodeType,
    pub demanded: usize,
    pub supplied: usize,
}

/// One row of "this matmul node demands `rows * cols` MMU tiles" so the
/// report can show *why* the Matmul column got multiplied. For a
/// [`SystolicArray`] node `rows = a_inputs.len()` and
/// `cols = w_inputs.len()`. For a plain [`MatmulT`] (par == 1) both are 1.
#[derive(Debug, Clone)]
pub struct MatmulLane {
    pub phase_idx: usize,
    pub rows: usize,
    pub cols: usize,
    pub tiles: usize,
}

#[derive(Debug, Clone)]
pub struct FabricCapacityReport {
    /// Per-(TileType, NodeType) inner composition (max one tile can host).
    pub tile_compositions: HashMap<TileType, HashMap<NodeType, usize>>,
    /// For each (TileType, NodeType) entry above, which template was the
    /// source of that maximum (so the report can self-justify).
    pub tile_composition_sources: HashMap<(TileType, NodeType), String>,
    /// Per-NodeType total capacity across the fabric.
    pub total_capacity: HashMap<NodeType, usize>,
    /// Raw fabric tile counts (so the report can show e.g. "12 IO tiles").
    pub fabric_tile_counts: HashMap<TileType, usize>,
    /// Per-Matmul-node lane breakdown (phase, parallel_factor, MMU tiles).
    /// Empty when the graph has no Matmul nodes.
    pub matmul_lanes: Vec<MatmulLane>,
    /// Names of the templates we decomposed the fabric with — the
    /// "where do the numbers come from" provenance.
    pub selected_template_names: Vec<String>,
    pub phases: Vec<PhaseDemand>,
    pub shortages: Vec<Shortage>,
}

impl FabricCapacityReport {
    pub fn ok(&self) -> bool {
        self.shortages.is_empty()
    }

    pub fn print_summary(&self) {
        println!("\nFabricCapacityCheck (template-decomposition):");

        println!(
            "  Templates considered ({}): {}",
            self.selected_template_names.len(),
            self.selected_template_names.join(", "),
        );

        println!("  Tile inner composition (max one tile can host):");
        let order_tt = [
            TileType::IO,
            TileType::MMU,
            TileType::PMU,
            TileType::CU,
            TileType::MU,
            TileType::Reserved,
        ];
        let order_nt = [
            NodeType::IO,
            NodeType::Matmul,
            NodeType::PMU,
            NodeType::ElementWise,
            NodeType::Meta,
        ];
        for tt in order_tt {
            let n_tiles = self.fabric_tile_counts.get(&tt).copied().unwrap_or(0);
            if n_tiles == 0 {
                continue;
            }
            let inner = self.tile_compositions.get(&tt);
            let cells: Vec<String> = order_nt
                .iter()
                .filter_map(|nt| {
                    let k = inner.and_then(|m| m.get(nt)).copied().unwrap_or(0);
                    if k == 0 {
                        None
                    } else {
                        let src = self
                            .tile_composition_sources
                            .get(&(tt, *nt))
                            .map(|s| format!(" via {s}"))
                            .unwrap_or_default();
                        Some(format!("{}={}{}", nt.name(), k, src))
                    }
                })
                .collect();
            let inner_str = if cells.is_empty() {
                "(unused)".to_string()
            } else {
                cells.join(", ")
            };
            println!("    {n_tiles}x {tt:?}: {inner_str}");
        }

        println!("  Fabric total operator capacity (upper bound):");
        let row: Vec<String> = order_nt
            .iter()
            .map(|nt| {
                format!(
                    "{}={}",
                    nt.name(),
                    self.total_capacity.get(nt).copied().unwrap_or(0)
                )
            })
            .collect();
        println!("    {}", row.join("  "));

        if !self.matmul_lanes.is_empty() {
            let total_tiles: usize = self.matmul_lanes.iter().map(|l| l.tiles).sum();
            println!(
                "  Matmul nodes ({}, {} MMU tile{} total — SystolicArray needs \
                 len(a_inputs) * len(w_inputs) MMU tiles):",
                self.matmul_lanes.len(),
                total_tiles,
                if total_tiles == 1 { "" } else { "s" },
            );
            for lane in &self.matmul_lanes {
                let pname = self
                    .phases
                    .get(lane.phase_idx)
                    .map(|p| p.phase_name.as_str())
                    .unwrap_or("?");
                println!(
                    "    phase {} '{}': {}x{} = {} MMU tiles",
                    lane.phase_idx, pname, lane.rows, lane.cols, lane.tiles,
                );
            }
        }

        for pd in &self.phases {
            let demand_cells: Vec<String> = order_nt
                .iter()
                .map(|nt| {
                    let need = pd.get(*nt);
                    let have = self.total_capacity.get(nt).copied().unwrap_or(0);
                    let over = if need > have { " (OVER)" } else { "" };
                    format!("{}={}/{}{}", nt.name(), need, have, over)
                })
                .collect();
            println!(
                "  phase {} '{}':  {}",
                pd.phase_idx,
                pd.phase_name,
                demand_cells.join("  ")
            );
        }

        if self.shortages.is_empty() {
            println!("  -> OK: every phase fits within the fabric's operator-class upper bound.");
        } else {
            println!(
                "  -> FAIL: {} shortage(s); these phases cannot fit regardless of packing.",
                self.shortages.len()
            );
            for s in &self.shortages {
                let name = self
                    .phases
                    .get(s.phase_idx)
                    .map(|p| p.phase_name.as_str())
                    .unwrap_or("?");
                println!(
                    "       phase {} '{name}': {} {} ops requested but only {} available",
                    s.phase_idx,
                    s.demanded,
                    s.node_type.name(),
                    s.supplied,
                );
            }
        }
    }
}

// ---------------------------------------------------------------------------
// MAIN CHECK
// ---------------------------------------------------------------------------

pub struct FabricCapacityCheck;

impl FabricCapacityCheck {
    /// Convenience: resolve templates from the production CSV
    /// ([`DEFAULT_PACKING_CSV`]) and run the check.
    pub fn run_from_default_csv(
        nodes: &[Box<dyn Node>],
        fabric: &CgraFabric,
        phases: &[PhaseSpec],
    ) -> Result<FabricCapacityReport, FabricCapacityReport> {
        let templates = resolve_packing_templates(nodes, DEFAULT_PACKING_CSV);
        Self::run(nodes, fabric, phases, &templates)
    }

    /// Run the check with an explicit template set.
    pub fn run(
        nodes: &[Box<dyn Node>],
        fabric: &CgraFabric,
        phases: &[PhaseSpec],
        templates: &[GroupTemplate],
    ) -> Result<FabricCapacityReport, FabricCapacityReport> {
        let n = nodes.len();

        let mut contexts: Vec<Option<usize>> =
            nodes.iter().map(|n| n.get_meta().context).collect();
        propagate_contexts_inplace(nodes, &mut contexts);

        let observed: Vec<usize> = {
            let mut s: Vec<usize> = contexts.iter().filter_map(|c| *c).collect();
            s.sort_unstable();
            s.dedup();
            s
        };

        let monolithic = phases.is_empty();
        let phase_names: Vec<String>;
        let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();

        if monolithic {
            phase_names = vec!["(monolithic)".to_string()];
            for &c in &observed {
                ctx_to_phase.insert(c, 0);
            }
        } else {
            phase_names = phases.iter().map(|p| p.name.clone()).collect();
            for (idx, p) in phases.iter().enumerate() {
                for &gid in &p.group_ids {
                    ctx_to_phase.insert(gid as usize, idx);
                }
            }
        }

        let primary_phase = |i: usize| -> Option<usize> {
            match contexts[i] {
                Some(c) => ctx_to_phase.get(&c).copied(),
                None => {
                    if monolithic {
                        Some(0)
                    } else {
                        None
                    }
                }
            }
        };

        let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::new();
        for (i, node) in nodes.iter().enumerate() {
            for ch in node.get_inputs() {
                ch_consumer.insert(ch, i);
            }
        }

        let mut node_phases: Vec<HashSet<usize>> = vec![HashSet::new(); n];
        for (i, node) in nodes.iter().enumerate() {
            let Some(p) = primary_phase(i) else { continue };
            node_phases[i].insert(p);
            for ch in node.get_outputs() {
                if let Some(&consumer) = ch_consumer.get(&ch) {
                    if let Some(cp) = primary_phase(consumer) {
                        node_phases[i].insert(cp);
                    }
                }
            }
        }

        // Per-node demand weight. A node consumes one tile of its NodeType by
        // default, EXCEPT for matmuls lowered to a `SystolicArray`: the
        // downtiler (see downtiler.rs::Operation::MatmulT par > 1 branch)
        // emits one `SystolicArray` node with `a_inputs.len() * w_inputs.len()`
        // PEs — that's the actual MMU-tile footprint. A plain `MatmulT`
        // (par == 1 path) is single-PE and weighs 1. All other op classes
        // are already expanded into `p` separate nodes by downtile, so their
        // per-node weight stays 1.
        let matmul_node_dims = |node: &Box<dyn Node>| -> Option<(usize, usize)> {
            if let Some(sa) = node.as_any().downcast_ref::<SystolicArray>() {
                let rows = sa.a_inputs.len().max(1);
                let cols = sa.w_inputs.len().max(1);
                Some((rows, cols))
            } else if node.as_any().downcast_ref::<MatmulT>().is_some() {
                Some((1, 1))
            } else {
                None
            }
        };

        let mut demand: Vec<HashMap<NodeType, usize>> =
            vec![HashMap::new(); phase_names.len()];
        let mut matmul_lanes: Vec<MatmulLane> = Vec::new();
        for (i, node) in nodes.iter().enumerate() {
            let nt = node_to_nodetype(node);
            let (w, dims) = match nt {
                NodeType::Matmul => match matmul_node_dims(node) {
                    Some((r, c)) => (r * c, Some((r, c))),
                    None => (1, None),
                },
                _ => (1, None),
            };
            for &p in &node_phases[i] {
                *demand[p].entry(nt).or_insert(0) += w;
                if let Some((rows, cols)) = dims {
                    matmul_lanes.push(MatmulLane {
                        phase_idx: p,
                        rows,
                        cols,
                        tiles: w,
                    });
                }
            }
        }

        let comp = tile_compositions(templates);
        let comp_sources = tile_composition_sources(templates);
        let total_capacity = fabric_operator_capacity(fabric, templates);
        let fabric_tile_counts = fabric.type_counts();

        let mut selected_template_names: Vec<String> =
            templates.iter().map(|t| t.name.clone()).collect();
        selected_template_names.sort();
        selected_template_names.dedup();

        let order_nt = [
            NodeType::IO,
            NodeType::Matmul,
            NodeType::PMU,
            NodeType::ElementWise,
            NodeType::Meta,
        ];
        let mut shortages = Vec::new();
        for (idx, d) in demand.iter().enumerate() {
            for nt in order_nt {
                let need = d.get(&nt).copied().unwrap_or(0);
                let have = total_capacity.get(&nt).copied().unwrap_or(0);
                if need > have {
                    shortages.push(Shortage {
                        phase_idx: idx,
                        node_type: nt,
                        demanded: need,
                        supplied: have,
                    });
                }
            }
        }

        let phases_out: Vec<PhaseDemand> = phase_names
            .iter()
            .enumerate()
            .map(|(i, name)| PhaseDemand {
                phase_idx: i,
                phase_name: name.clone(),
                demand: demand[i].clone(),
            })
            .collect();

        let report = FabricCapacityReport {
            tile_compositions: comp,
            tile_composition_sources: comp_sources,
            total_capacity,
            fabric_tile_counts,
            matmul_lanes,
            selected_template_names,
            phases: phases_out,
            shortages,
        };

        if report.ok() {
            Ok(report)
        } else {
            Err(report)
        }
    }
}

fn propagate_contexts_inplace(nodes: &[Box<dyn Node>], contexts: &mut [Option<usize>]) {
    let mut channel_to_producer: HashMap<ChannelID, usize> = HashMap::new();
    for (idx, node) in nodes.iter().enumerate() {
        for ch in node.get_outputs() {
            channel_to_producer.insert(ch, idx);
        }
    }
    let mut changed = true;
    while changed {
        changed = false;
        for idx in 0..nodes.len() {
            if contexts[idx].is_some() {
                continue;
            }
            for ch in nodes[idx].get_inputs() {
                if let Some(&pred) = channel_to_producer.get(&ch) {
                    if let Some(c) = contexts[pred] {
                        contexts[idx] = Some(c);
                        changed = true;
                        break;
                    }
                }
            }
        }
    }
}

// ============================================================================
// TESTS
// ============================================================================

#[cfg(test)]
mod tests {
    use super::*;

    use crate::hwsim::graph::nodes::{Bufferize, MatmulT, Node, Promote};
    use crate::hwsim::passes::placer::default_fabric;
    use dam::channel::ChannelID;

    fn default_templates() -> Vec<GroupTemplate> {
        generate_templates_with_limits(TemplateLimits::default())
    }

    fn matmul_node(ctx: Option<usize>) -> Box<dyn Node> {
        matmul_node_pf(ctx, 1)
    }

    fn matmul_node_pf(ctx: Option<usize>, parallel_factor: u32) -> Box<dyn Node> {
        let a = ChannelID::new();
        let b = ChannelID::new();
        let psum = ChannelID::new();
        let mut m = MatmulT::new(a, None, None, psum, b, None, 0, 1, false);
        m.meta.context = ctx;
        m.meta.parallel_factor = parallel_factor;
        Box::new(m)
    }

    fn matmul_node_in_out(
        ctx: Option<usize>,
        a_in: ChannelID,
        psum_out: ChannelID,
        b_in: ChannelID,
    ) -> Box<dyn Node> {
        let mut m = MatmulT::new(a_in, None, None, psum_out, b_in, None, 0, 1, false);
        m.meta.context = ctx;
        Box::new(m)
    }

    fn bufferize_node(
        ctx: Option<usize>,
        data_in: ChannelID,
        data_out: ChannelID,
    ) -> Box<dyn Node> {
        let mut b = Bufferize::new(data_in, data_out, 0);
        b.meta.context = ctx;
        Box::new(b)
    }

    fn promote_node(ctx: Option<usize>, input: ChannelID, output: ChannelID) -> Box<dyn Node> {
        let mut p = Promote::new(input, output, 0);
        p.meta.context = ctx;
        Box::new(p)
    }

    #[test]
    fn tile_compositions_sanity_for_default_templates() {
        let tpls = default_templates();
        let comp = tile_compositions(&tpls);

        let io = &comp[&TileType::IO];
        assert_eq!(io.get(&NodeType::IO).copied(), Some(1));
        assert!(io.get(&NodeType::Meta).copied().unwrap_or(0) >= 1);

        let mmu = &comp[&TileType::MMU];
        assert_eq!(mmu.get(&NodeType::Matmul).copied(), Some(1));
        assert_eq!(mmu.get(&NodeType::ElementWise).copied(), Some(1));
        assert!(mmu.get(&NodeType::Meta).copied().unwrap_or(0) >= 1);

        let pmu = &comp[&TileType::PMU];
        assert_eq!(pmu.get(&NodeType::PMU).copied(), Some(1));
        assert_eq!(pmu.get(&NodeType::ElementWise).copied(), Some(1));
        assert!(pmu.get(&NodeType::Meta).copied().unwrap_or(0) >= 1);

        let cu = &comp[&TileType::CU];
        assert_eq!(cu.get(&NodeType::ElementWise).copied(), Some(2));
        assert!(cu.get(&NodeType::Meta).copied().unwrap_or(0) >= 1);
    }

    #[test]
    fn fabric_operator_capacity_default() {
        let tpls = default_templates();
        let cap = fabric_operator_capacity(&default_fabric(), &tpls);

        assert_eq!(cap[&NodeType::IO], 12);
        assert_eq!(cap[&NodeType::Matmul], 16);
        assert_eq!(cap[&NodeType::PMU], 36);
        // EW: MMU + PMU + CU contribute. Lower bound: 16+36+16*2 = 84.
        assert!(cap[&NodeType::ElementWise] >= 84);
        // Meta is much larger than 36 because every tile type can host metas.
        assert!(cap[&NodeType::Meta] > 100, "got {}", cap[&NodeType::Meta]);
    }

    #[test]
    fn tile_composition_sources_attribute_the_winner() {
        let tpls = default_templates();
        let src = tile_composition_sources(&tpls);

        // The Matmul-on-MMU winner should be a MATMUL_* template.
        let n = src
            .get(&(TileType::MMU, NodeType::Matmul))
            .expect("MMU/Matmul source");
        assert!(n.starts_with("MATMUL"), "got {n}");

        // The IO/IO winner should be an IO_* template.
        let n = src.get(&(TileType::IO, NodeType::IO)).expect("IO/IO source");
        assert!(n.starts_with("IO"), "got {n}");
    }

    #[test]
    fn fits_trivially() {
        let fabric = default_fabric();
        let tpls = default_templates();
        let nodes: Vec<Box<dyn Node>> = (0..4).map(|_| matmul_node(Some(0))).collect();
        let report = FabricCapacityCheck::run(&nodes, &fabric, &[], &tpls)
            .expect("4 Matmuls fit on default");
        assert_eq!(report.phases.len(), 1);
        assert_eq!(report.phases[0].get(NodeType::Matmul), 4);
        assert!(report.ok());
    }

    fn systolic_array_node(ctx: Option<usize>, n: usize) -> Box<dyn Node> {
        let a: Vec<ChannelID> = (0..n).map(|_| ChannelID::new()).collect();
        let w: Vec<ChannelID> = (0..n).map(|_| ChannelID::new()).collect();
        let c: Vec<ChannelID> = (0..n).map(|_| ChannelID::new()).collect();
        let mut sa = SystolicArray::new(a, w, c, n);
        sa.meta.context = ctx;
        Box::new(sa)
    }

    #[test]
    fn systolic_array_demand_is_len_a_times_len_w() {
        let fabric = default_fabric();
        let tpls = default_templates();

        // n=4 -> 4x4 = 16 MMU tiles for a single SystolicArray. Default
        // fabric has exactly 16 MMU tiles -> still legal but maxed out.
        let nodes: Vec<Box<dyn Node>> = vec![systolic_array_node(Some(0), 4)];
        let report = FabricCapacityCheck::run(&nodes, &fabric, &[], &tpls)
            .expect("4x4 systolic array exactly fits 16 MMU tiles");
        assert_eq!(report.phases[0].get(NodeType::Matmul), 16);
        assert_eq!(report.matmul_lanes.len(), 1);
        assert_eq!(report.matmul_lanes[0].rows, 4);
        assert_eq!(report.matmul_lanes[0].cols, 4);
        assert_eq!(report.matmul_lanes[0].tiles, 16);

        // n=5 -> 25 MMU tiles, exceeding the 16 available MMU tiles.
        let nodes: Vec<Box<dyn Node>> = vec![systolic_array_node(Some(0), 5)];
        let report = FabricCapacityCheck::run(&nodes, &fabric, &[], &tpls)
            .expect_err("5x5 systolic array (25 tiles) must overflow 16 MMU tiles");
        let s = report
            .shortages
            .iter()
            .find(|s| s.node_type == NodeType::Matmul)
            .expect("Matmul shortage");
        assert_eq!(s.demanded, 25);
        assert_eq!(s.supplied, 16);
    }

    #[test]
    fn plain_matmul_t_weighs_one_tile() {
        let fabric = default_fabric();
        let tpls = default_templates();
        // A single MatmulT (par == 1 lowering) should still cost exactly 1
        // MMU tile, regardless of any leftover parallel_factor on its meta.
        let mut node = matmul_node_pf(Some(0), 4); // pf on meta ignored
        node.get_meta_mut().parallel_factor = 4;
        let nodes: Vec<Box<dyn Node>> = vec![node];
        let report = FabricCapacityCheck::run(&nodes, &fabric, &[], &tpls)
            .expect("plain MatmulT (par == 1 path) costs 1 MMU tile");
        assert_eq!(report.phases[0].get(NodeType::Matmul), 1);
        assert_eq!(report.matmul_lanes.len(), 1);
        assert_eq!(report.matmul_lanes[0].rows, 1);
        assert_eq!(report.matmul_lanes[0].cols, 1);
        assert_eq!(report.matmul_lanes[0].tiles, 1);
    }

    #[test]
    fn exceeds_matmul_capacity() {
        let fabric = default_fabric();
        let tpls = default_templates();
        let nodes: Vec<Box<dyn Node>> = (0..20).map(|_| matmul_node(Some(0))).collect();
        let report = FabricCapacityCheck::run(&nodes, &fabric, &[], &tpls)
            .expect_err("20 Matmuls must exceed default fabric");
        assert!(report
            .shortages
            .iter()
            .any(|s| s.node_type == NodeType::Matmul && s.demanded == 20 && s.supplied == 16));
    }

    #[test]
    fn lots_of_metas_fit_because_metas_pack_everywhere() {
        let fabric = default_fabric();
        let tpls = default_templates();
        let meta_cap = fabric_operator_capacity(&fabric, &tpls)[&NodeType::Meta];
        assert!(
            meta_cap >= 100,
            "default fabric should host >=100 metas, got {meta_cap}"
        );

        let nodes: Vec<Box<dyn Node>> = (0..100)
            .map(|_| promote_node(Some(0), ChannelID::new(), ChannelID::new()))
            .collect();
        let report = FabricCapacityCheck::run(&nodes, &fabric, &[], &tpls)
            .expect("100 Metas fit within the fabric's Meta capacity");
        assert_eq!(report.phases[0].get(NodeType::Meta), 100);
    }

    #[test]
    fn meta_overflow_when_demand_exceeds_global_capacity() {
        let fabric = default_fabric();
        let tpls = default_templates();
        let meta_cap = fabric_operator_capacity(&fabric, &tpls)[&NodeType::Meta];
        let demand = meta_cap + 1;
        let nodes: Vec<Box<dyn Node>> = (0..demand)
            .map(|_| promote_node(Some(0), ChannelID::new(), ChannelID::new()))
            .collect();
        let report = FabricCapacityCheck::run(&nodes, &fabric, &[], &tpls)
            .expect_err("Meta demand above global capacity must fail");
        let s = report
            .shortages
            .iter()
            .find(|s| s.node_type == NodeType::Meta)
            .expect("shortage on Meta");
        assert_eq!(s.demanded, demand);
        assert_eq!(s.supplied, meta_cap);
    }

    #[test]
    fn carryover_counts_in_both_phases() {
        let fabric = default_fabric();
        let tpls = default_templates();
        let a = ChannelID::new();
        let bridge = ChannelID::new();
        let b = ChannelID::new();
        let psum = ChannelID::new();

        let producer = bufferize_node(Some(0), a, bridge);
        let consumer = matmul_node_in_out(Some(1), bridge, psum, b);
        let nodes: Vec<Box<dyn Node>> = vec![producer, consumer];

        let phases = vec![
            PhaseSpec {
                name: "a".into(),
                group_ids: vec![0],
            },
            PhaseSpec {
                name: "b".into(),
                group_ids: vec![1],
            },
        ];

        let report = FabricCapacityCheck::run(&nodes, &fabric, &phases, &tpls)
            .expect("fits trivially");
        assert_eq!(report.phases.len(), 2);

        assert_eq!(report.phases[0].get(NodeType::PMU), 1);
        assert_eq!(report.phases[1].get(NodeType::PMU), 1);
        assert_eq!(report.phases[1].get(NodeType::Matmul), 1);
        assert_eq!(report.phases[0].get(NodeType::Matmul), 0);
    }

    // ----------------------------------------------------------------------
    // resolve_packing_templates
    // ----------------------------------------------------------------------

    #[test]
    fn resolve_falls_back_when_csv_missing() {
        let nodes: Vec<Box<dyn Node>> = vec![matmul_node(Some(0))];
        let resolved = resolve_packing_templates(
            &nodes,
            "/definitely/not/a/real/path/__missing_packing_csv__.csv",
        );
        let expected = generate_templates_with_limits(TemplateLimits::default());

        let mut got_names: Vec<_> = resolved.iter().map(|t| t.name.clone()).collect();
        let mut exp_names: Vec<_> = expected.iter().map(|t| t.name.clone()).collect();
        got_names.sort();
        exp_names.sort();
        assert_eq!(got_names, exp_names);
    }

    #[test]
    fn resolve_reads_winning_row_from_csv() {
        use std::io::Write;
        let dir = std::env::temp_dir().join(format!(
            "hwsim_fcc_resolve_csv_{}",
            std::process::id()
        ));
        let _ = std::fs::create_dir_all(&dir);
        let csv = dir.join("packing.csv");
        // Mirror the detailed-CSV schema rescore_from_csv expects.
        // (We hand-craft only the columns it actually consults.)
        let header = "Rank,Score,Templates,TotalNodes,PackedNodes,PackRate,NumGroups,AvgUtilization,\
                      IO_Util,Meta_Util,Matmul_Util,ElementWise_Util,PMU_Util";
        // Templates separator inside the CSV is '|', not ',' (see save_results_to_csv).
        let row1 = "1,-10.00,MATMUL_ONLY|IO_0META,10,10,100,2,80,0,100,100,0,0";
        let mut f = std::fs::File::create(&csv).unwrap();
        writeln!(f, "{}", header).unwrap();
        writeln!(f, "{}", row1).unwrap();
        drop(f);

        let nodes: Vec<Box<dyn Node>> = vec![matmul_node(Some(0))];
        let resolved = resolve_packing_templates(&nodes, csv.to_str().unwrap());

        let names: Vec<String> = resolved.iter().map(|t| t.name.clone()).collect();
        assert!(
            names.iter().any(|n| n == "MATMUL_ONLY"),
            "expected MATMUL_ONLY in {names:?}"
        );
        assert!(
            names.iter().any(|n| n == "IO_0META"),
            "expected IO_0META in {names:?}"
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn resolve_policy_row_expands_to_full_library() {
        use std::io::Write;
        let dir = std::env::temp_dir().join(format!(
            "hwsim_fcc_resolve_policy_{}",
            std::process::id()
        ));
        let _ = std::fs::create_dir_all(&dir);
        let csv = dir.join("packing.csv");
        let header = "Rank,Score,Templates,TotalNodes,PackedNodes,PackRate,NumGroups,AvgUtilization,\
                      IO_Util,Meta_Util,Matmul_Util,ElementWise_Util,PMU_Util";
        // POLICY rows: rescore_and_display parses the suffix by commas, so we MUST
        // quote the cell to keep them inside one CSV field. The pipe-based template
        // separator is then irrelevant because there's only one template here.
        let row = "1,-1.00,\"POLICY:pmuM=4,ioM=4,cuM=4,mmPre=4,mmPost=4\",1,1,100,1,100,0,100,0,0,0";
        let mut f = std::fs::File::create(&csv).unwrap();
        writeln!(f, "{}", header).unwrap();
        writeln!(f, "{}", row).unwrap();
        drop(f);

        let nodes: Vec<Box<dyn Node>> = vec![matmul_node(Some(0))];
        let resolved = resolve_packing_templates(&nodes, csv.to_str().unwrap());

        let names: Vec<String> = resolved.iter().map(|t| t.name.clone()).collect();
        assert!(names.iter().any(|n| n == "MATMUL_4PRE_4POST"));
        assert!(names.iter().any(|n| n == "PMU_4META"));

        let _ = std::fs::remove_dir_all(&dir);
    }
}

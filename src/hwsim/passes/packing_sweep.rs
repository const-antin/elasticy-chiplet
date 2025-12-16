// packed_sweep.rs
//
// Iteration-space file: multi-graph sweep over a small knob space.
// Keeps public interfaces: sweep_template_combinations_multi, run_template_sweep_multi, run_template_sweep_multi_with_threads.
//
// This sweep writes a SINGLE policy token into template_names (Vec<String>),
// so CSVs stay small and rescore_and_display can reconstruct templates.

use std::collections::HashMap;

use crate::hwsim::graph::nodes::Node;
use rayon::{ThreadPoolBuilder, prelude::*};

use crate::hwsim::passes::packed_packing::{
    PackingMetrics,
    GraphPackingCtx,
    GroupTemplate,
    TemplateLimits,
    generate_templates_with_limits,
    pack_graph_with_templates_ctx,
    save_results_to_file,
    save_results_to_csv,
    save_detailed_csv,
};

#[derive(Clone, Debug)]
struct SweepPolicy {
    lim: TemplateLimits,
}

impl SweepPolicy {
    fn token(&self) -> String {
        format!(
            "POLICY:pmuM={},pmuC={},ioM={},cuM={},mmPre={},mmPost={},meta={}",
            self.lim.pmu_meta_max,
            if self.lim.pmu_add_compute { 1 } else { 0 },
            self.lim.io_meta_max,
            self.lim.compute_meta_max,
            self.lim.matmul_pre_meta_max,
            self.lim.matmul_post_meta_max,
            self.lim.meta_chain_max,
        )
    }
}

fn build_policies() -> Vec<SweepPolicy> {
    // Small, structured grid that actually matters.
    // You can add/remove points without blowing up the search.
    let mut ps = Vec::new();

    let pmu_m = [0usize, 1, 2, 3];
    let io_m  = [0usize, 1, 2, 3];
    let cu_m  = [0usize, 1, 2, 3];
    let mm_pre= [0usize, 1, 2, 3];
    let mm_post=[0usize, 1, 2];
    let meta  = [1usize, 2, 3, 4];

    // Instead of full cartesian, sample “diagonal” + a few extremes.
    for &k in &[0usize, 1, 2, 3] {
        ps.push(SweepPolicy {
            lim: TemplateLimits {
                pmu_meta_max: k,
                pmu_add_compute: true,
                io_meta_max: k,
                compute_meta_max: k,
                include_compute_direct: true,
                matmul_pre_meta_max: k,
                matmul_post_meta_max: (k.min(2)),
                meta_chain_max: (k.max(1)).min(4),
                include_matmul_only: true,
            }
        });
    }

    // A few targeted points (bigger matmul meta windows, smaller meta chains, etc.)
    for &pre in &mm_pre {
        for &post in &mm_post {
            ps.push(SweepPolicy {
                lim: TemplateLimits {
                    pmu_meta_max: 2,
                    pmu_add_compute: true,
                    io_meta_max: 2,
                    compute_meta_max: 2,
                    include_compute_direct: true,
                    matmul_pre_meta_max: pre,
                    matmul_post_meta_max: post,
                    meta_chain_max: 3,
                    include_matmul_only: true,
                }
            });
        }
    }

    for &m in &meta {
        ps.push(SweepPolicy {
            lim: TemplateLimits {
                pmu_meta_max: 2,
                pmu_add_compute: true,
                io_meta_max: 2,
                compute_meta_max: 2,
                include_compute_direct: true,
                matmul_pre_meta_max: 2,
                matmul_post_meta_max: 1,
                meta_chain_max: m,
                include_matmul_only: true,
            }
        });
    }

    // Dedup by token
    let mut seen = std::collections::HashSet::new();
    ps.into_iter().filter(|p| seen.insert(p.token())).collect()
}

/// Build contexts once per graph.
fn build_ctxs(graphs: &[Vec<Box<dyn Node>>]) -> Vec<GraphPackingCtx> {
    graphs.iter().map(|g| {
        // call the same builder through pack_graph_with_templates_ctx by constructing ctx
        // We can’t access build_packing_ctx directly here (it’s in packed_packing.rs as private),
        // so we reconstruct by calling pack_graph_with_templates_ctx on-the-fly? That would be expensive.
        //
        // Workaround: GraphPackingCtx is public; replicate the ctx builder logic here.
        use dam::channel::ChannelID;
        use crate::hwsim::passes::nodetype::{NodeType, NodeTypeVisitor};

        fn node_to_nodetype(node: &Box<dyn Node>) -> NodeType {
            let mut visitor = NodeTypeVisitor {};
            node.accept(&mut visitor).downcast_ref::<NodeType>().unwrap().clone()
        }
        fn is_exclusive(node: &Box<dyn Node>) -> bool {
            use crate::hwsim::graph::nodes;
            node.as_any().downcast_ref::<nodes::Partition>().is_some()
                || node.as_any().downcast_ref::<nodes::Broadcast>().is_some()
                || node.as_any().downcast_ref::<nodes::Reassemble>().is_some()
        }

        let node_types: Vec<NodeType> = g.iter().map(node_to_nodetype).collect();
        let exclusive_flags: Vec<bool> = g.iter().map(is_exclusive).collect();

        let mut channel_producers: HashMap<ChannelID, usize> = HashMap::new();
        let mut channel_consumers: HashMap<ChannelID, usize> = HashMap::new();

        for (i, node) in g.iter().enumerate() {
            for &output in node.get_outputs().iter() {
                if channel_producers.insert(output, i).is_some() {
                    panic!("Channel {:?} has multiple producers", output);
                }
            }
            for &input in node.get_inputs().iter() {
                if channel_consumers.insert(input, i).is_some() {
                    panic!("Channel {:?} has multiple consumers", input);
                }
            }
        }

        GraphPackingCtx {
            graph: g,
            node_types,
            exclusive_flags,
            channel_producers,
            channel_consumers,
        }
    }).collect()
}

pub fn sweep_template_combinations_multi(
    graphs: &[Vec<Box<dyn Node>>],
) -> Vec<(Vec<String>, PackingMetrics)> {
    println!("Running *multi-graph* sweep over {} graphs...\n", graphs.len());

    let ctxs = build_ctxs(graphs);
    let policies = build_policies();

    let mut results: Vec<(Vec<String>, PackingMetrics)> = policies
        .par_iter()
        .map(|pol| {
            let templates: Vec<GroupTemplate> = generate_templates_with_limits(pol.lim);

            // aggregate metrics
            let mut total_nodes = 0usize;
            let mut total_packed_nodes = 0usize;
            let mut total_groups = 0usize;

            let mut groups_by_template: HashMap<String, usize> = HashMap::new();
            let mut tpl_util_weighted_sum: HashMap<String, f64> = HashMap::new();
            let mut tpl_group_count: HashMap<String, usize> = HashMap::new();

            let mut node_type_slots_available: HashMap<crate::hwsim::passes::nodetype::NodeType, usize> = HashMap::new();
            let mut node_type_slots_used: HashMap<crate::hwsim::passes::nodetype::NodeType, usize> = HashMap::new();
            let mut node_type_utilization: HashMap<crate::hwsim::passes::nodetype::NodeType, f64> = HashMap::new();

            for ctx in &ctxs {
                let (m, _groups) = pack_graph_with_templates_ctx(ctx, &templates);

                total_nodes += m.total_nodes;
                total_packed_nodes += m.packed_nodes;
                total_groups += m.num_groups;

                for (tpl, &count) in m.groups_by_template.iter() {
                    *groups_by_template.entry(tpl.clone()).or_insert(0) += count;
                    let util = m.utilization_by_template.get(tpl).copied().unwrap_or(0.0);
                    *tpl_util_weighted_sum.entry(tpl.clone()).or_insert(0.0) += util * (count as f64);
                    *tpl_group_count.entry(tpl.clone()).or_insert(0) += count;
                }

                for (nt, &avail) in m.node_type_counts.iter() {
                    *node_type_slots_available.entry(*nt).or_insert(0) += avail;
                }
                for (nt, &used) in m.packed_node_type_counts.iter() {
                    *node_type_slots_used.entry(*nt).or_insert(0) += used;
                }
            }

            let mut utilization_by_template: HashMap<String, f64> = HashMap::new();
            for (tpl, &cnt) in tpl_group_count.iter() {
                if cnt > 0 {
                    let sum = tpl_util_weighted_sum.get(tpl).copied().unwrap_or(0.0);
                    utilization_by_template.insert(tpl.clone(), sum / (cnt as f64));
                }
            }

            for (nt, &avail) in node_type_slots_available.iter() {
                let used = node_type_slots_used.get(nt).copied().unwrap_or(0);
                let util = if avail > 0 { 100.0 * used as f64 / avail as f64 } else { 0.0 };
                node_type_utilization.insert(*nt, util);
            }

            let metrics = PackingMetrics {
                total_nodes,
                packed_nodes: total_packed_nodes,
                num_groups: total_groups,
                groups_by_template,
                utilization_by_template,
                node_type_counts: node_type_slots_available,
                packed_node_type_counts: node_type_slots_used,
                node_type_utilization,
            };

            (vec![pol.token()], metrics)
        })
        .collect();

    results.par_sort_by(|a, b| a.1.score().partial_cmp(&b.1.score()).unwrap());
    results
}

pub fn run_template_sweep_multi(
    graphs: &[Vec<Box<dyn Node>>],
) -> Vec<(Vec<String>, PackingMetrics)> {
    println!("🔍 Starting Multi-Program Sweep...\n");
    let results = sweep_template_combinations_multi(graphs);

    let _ = save_results_to_file(&results, "packing_sweep_results_multi.txt");
    let _ = save_results_to_csv(&results, "packing_sweep_results_multi.csv");
    let _ = save_detailed_csv(&results, "packing_sweep_results_multi_detailed.csv");

    println!("\n🏆 TOP 10 CONFIGURATIONS (multi-graph):\n");
    for (rank, (names, metrics)) in results.iter().take(10).enumerate() {
        println!("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━");
        println!("Rank #{}: Score = {:.2}", rank + 1, -metrics.score());
        println!("Policy: {}", names.join(", "));
        metrics.print_report();
        println!();
    }

    results
}

pub fn run_template_sweep_multi_with_threads(
    graphs: &[Vec<Box<dyn Node>>],
) -> Vec<(Vec<String>, PackingMetrics)> {
    ThreadPoolBuilder::new()
        .num_threads(16)
        .build()
        .unwrap()
        .install(|| run_template_sweep_multi(graphs))
}

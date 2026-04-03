use std::collections::{HashMap};
use crate::hwsim::{graph::nodes::Node, passes::{nodetype::NodeType, packed_packing::build_packing_ctx}};
use rayon::{ThreadPoolBuilder, prelude::*};
use crate::hwsim::passes::packed_packing::{
    PackingMetrics,
    GraphPackingCtx,
    GroupTemplate,
    pack_graph_with_templates_ctx,
    save_results_to_file,
    save_results_to_csv,
    save_detailed_csv,
};

// ============================================================================
// TEMPLATE GENERATION
// ============================================================================

/// Generate variants of PMU groups with different numbers of Meta nodes
fn generate_pmu_variants() -> Vec<GroupTemplate> {
    let mut variants = Vec::new();

    // PMU with 1-2 Meta nodes
    for num_metas in 0..=2 {
        let mut types = vec![NodeType::PMU];
        types.extend(vec![NodeType::Meta; num_metas]);
        
        let mut connections = vec![(-1, 0, 4)]; // External to PMU
        for i in 0..num_metas {
            connections.push((i as isize, (i + 1) as isize, 4));
        }
        connections.push((num_metas as isize, (num_metas + 1) as isize, 4)); // To output
        
        variants.push(GroupTemplate {
            name: format!("PMU_{}META", num_metas),
            types,
            connections,
        });
    }

    // PMU with 1 Meta and compute nodes
    for num_metas in 0..=2 {
        let mut types = vec![NodeType::PMU];
        types.extend(vec![NodeType::Meta; num_metas]);
        // append a compute node after the metas
        types.push(NodeType::ElementWise);

        let mut connections = vec![(-1, 0, 4)]; // External to PMU
        for i in 0..types.len() - 1 {
            connections.push((i as isize, (i + 1) as isize, 4));
        }
        // to output
        connections.push(((types.len() - 1) as isize, types.len() as isize, 4));

        variants.push(GroupTemplate {
            name: format!("PMU_{}META_COMPUTE", num_metas),
            types,
            connections,
        });
    }
    
    variants
}

/// Generate variants of IO groups
fn generate_io_variants() -> Vec<GroupTemplate> {
    let mut variants = Vec::new();
    
    for num_metas in 0..=2 {
        let mut types = vec![NodeType::IO];
        types.extend(vec![NodeType::Meta; num_metas]);
        
        let mut connections = vec![(-1, 0, 4)];
        for i in 0..num_metas {
            connections.push((i as isize, (i + 1) as isize, 4));
        }
        connections.push((num_metas as isize, (num_metas + 1) as isize, 4));
        
        variants.push(GroupTemplate {
            name: format!("IO_{}META", num_metas),
            types,
            connections,
        });
    }
    
    variants
}

/// Generate compute group variants (ElementWise -> Meta -> ElementWise patterns)
fn generate_compute_variants() -> Vec<GroupTemplate> {
    let mut variants = Vec::new();
    
    // Direct ElementWise to ElementWise with trailing Meta
    variants.push(GroupTemplate {
        name: "COMPUTE_DIRECT".to_string(),
        types: vec![NodeType::ElementWise, NodeType::ElementWise, NodeType::Meta],
        connections: vec![
            (-1, 0, 4),
            (0, 1, 4),
            (1, 2, 4),
            (2, 3, 4),
        ],
    });
    
    // ElementWise -> N Metas -> ElementWise
    for num_metas in 1..=2 {
        let mut types = vec![NodeType::ElementWise];
        types.extend(vec![NodeType::Meta; num_metas]);
        types.push(NodeType::ElementWise);
        
        let mut connections = vec![(-1, 0, 4)];
        for i in 0..=num_metas {
            connections.push((i as isize, (i + 1) as isize, 4));
        }
        connections.push(((num_metas + 1) as isize, (num_metas + 2) as isize, 4));
        
        // Add bypass from first ElementWise to last ElementWise if we have metas
        if num_metas > 0 {
            connections.push((0, (num_metas + 1) as isize, 4));
        }
        
        variants.push(GroupTemplate {
            name: format!("COMPUTE_{}META", num_metas),
            types,
            connections,
        });
    }

    for num_metas in 0..=2 {
        let mut types = vec![NodeType::ElementWise];
        types.extend(vec![NodeType::Meta; num_metas]);
        
        let mut connections = vec![(-1, 0, 4)];
        for i in 0..num_metas {
            connections.push((i as isize, (i + 1) as isize, 4));
        }
        connections.push((num_metas as isize, (num_metas + 1) as isize, 4)); // To output
        
        variants.push(GroupTemplate {
            name: format!("COMPUTE_{}META_NOEW", num_metas),
            types,
            connections,
        });
    }
    
    variants
}

/// Generate matmul group variants
fn generate_matmul_variants() -> Vec<GroupTemplate> {
    let mut variants = Vec::new();
    
    // Matmul -> N Metas -> ElementWise -> M Metas
    for pre_metas in 0..=2 {
        for post_metas in 0..=1 {
            let mut types = vec![NodeType::Matmul];
            types.extend(vec![NodeType::Meta; pre_metas]);
            types.push(NodeType::ElementWise);
            types.extend(vec![NodeType::Meta; post_metas]);
            
            let mut connections = vec![(-1, 0, 4)];
            for i in 0..(types.len() - 1) {
                connections.push((i as isize, (i + 1) as isize, 4));
            }
            connections.push(((types.len() - 1) as isize, types.len() as isize, 4));
            
            variants.push(GroupTemplate {
                name: format!("MATMUL_{}PRE_{}POST", pre_metas, post_metas),
                types,
                connections,
            });
        }
    }
    
    variants
}

/// Generate Meta chain variants
fn generate_meta_variants() -> Vec<GroupTemplate> {
    let mut variants = Vec::new();
    
    for num_metas in 1..=3 {
        let types = vec![NodeType::Meta; num_metas];
        
        let mut connections = vec![(-1, 0, 4)];
        for i in 0..(num_metas - 1) {
            connections.push((i as isize, (i + 1) as isize, 4));
        }
        connections.push(((num_metas - 1) as isize, num_metas as isize, 4));
        
        variants.push(GroupTemplate {
            name: format!("META_CHAIN_{}", num_metas),
            types,
            connections,
        });
    }
    
    variants
}

pub fn generate_all_template_variants() -> Vec<GroupTemplate> {
    let mut all_variants = Vec::new();
    
    all_variants.extend(generate_pmu_variants());
    all_variants.extend(generate_io_variants());
    all_variants.extend(generate_compute_variants());
    all_variants.extend(generate_matmul_variants());
    all_variants.extend(generate_meta_variants());
    // all_variants.extend(generate_partition_variants());
    
    all_variants
}

// ============================================================================
// TEMPLATE SWEEP
// ============================================================================

fn template_combinations(
    all_variants: &[GroupTemplate],
) -> Vec<Vec<GroupTemplate>> {
    let mut by_category: HashMap<&str, Vec<&GroupTemplate>> = HashMap::new();
    for variant in all_variants {
        let category = variant.name.split('_').next().unwrap_or("UNKNOWN");
        by_category.entry(category).or_default().push(variant);
    }

    let bind0 = vec![];
    let bind1 = vec![];
    let bind2 = vec![];
    let bind3 = vec![];
    let bind4 = vec![];

    let pmus    = by_category.get("PMU").unwrap_or(&bind0);
    let ios     = by_category.get("IO").unwrap_or(&bind1);
    let computes= by_category.get("COMPUTE").unwrap_or(&bind2);
    let matmuls = by_category.get("MATMUL").unwrap_or(&bind3);
    let metas   = by_category.get("META").unwrap_or(&bind4);

    let mut combos = Vec::new();
    for pmu in pmus {
        for io in ios {
            for compute in computes {
                for matmul in matmuls {
                    for meta in metas {
                        combos.push(vec![
                            (*pmu).clone(),
                            (*io).clone(),
                            (*compute).clone(),
                            (*matmul).clone(),
                            (*meta).clone(),
                        ]);
                    }
                }
            }
        }
    }
    combos
}

/// Sweep template combinations across *multiple* graphs, aggregating metrics.
/// For each template set, we:
///   - pack each graph with those templates,
///   - aggregate packing metrics across graphs,
///   - compute a single aggregated `PackingMetrics`.
///
/// The return type matches the single-graph sweep so you can reuse
/// `save_results_to_file/save_detailed_csv` and `rescore_from_csv`.
pub fn sweep_template_combinations_multi(
    graphs: &[Vec<Box<dyn Node>>],
) -> Vec<(Vec<String>, PackingMetrics)> {
    let all_variants = generate_all_template_variants();

    println!("Generated {} template variants", all_variants.len());
    println!("Running *multi-graph* template sweep over {} graphs...\n", graphs.len());

    // Build contexts once per graph
    let ctxs: Vec<GraphPackingCtx> = graphs.iter().map(|g| build_packing_ctx(g)).collect();

    let combos = template_combinations(&all_variants);

    let mut results: Vec<(Vec<String>, PackingMetrics)> = combos
        .par_iter()
        .map(|templates| {
            // Aggregated metrics across all graphs
            println!("Rayon threads: {}", rayon::current_num_threads());
            let mut total_nodes = 0usize;
            let mut total_packed_nodes = 0usize;
            let mut total_groups = 0usize;
            let mut groups_by_template: HashMap<String, usize> = HashMap::new();
            let mut tpl_util_weighted_sum: HashMap<String, f64> = HashMap::new();
            let mut tpl_group_count: HashMap<String, usize> = HashMap::new();
            let mut node_type_slots_available: HashMap<NodeType, usize> = HashMap::new();
            let mut node_type_slots_used: HashMap<NodeType, usize> = HashMap::new();

            for ctx in &ctxs {
                let (metrics, _groups) = pack_graph_with_templates_ctx(ctx, templates);

                total_nodes       += metrics.total_nodes;
                total_packed_nodes+= metrics.packed_nodes;
                total_groups      += metrics.num_groups;

                for (tpl_name, count) in metrics.groups_by_template.iter() {
                    *groups_by_template.entry(tpl_name.clone()).or_insert(0) += *count;

                    let util = metrics.utilization_by_template.get(tpl_name).copied().unwrap_or(0.0);
                    *tpl_util_weighted_sum.entry(tpl_name.clone()).or_insert(0.0)
                        += util * (*count as f64);

                    *tpl_group_count.entry(tpl_name.clone()).or_insert(0) += *count;
                }

                for (nt, avail) in metrics.node_type_counts.iter() {
                    *node_type_slots_available.entry(*nt).or_insert(0) += *avail;
                }
                for (nt, used) in metrics.packed_node_type_counts.iter() {
                    *node_type_slots_used.entry(*nt).or_insert(0) += *used;
                }
            }

            let mut utilization_by_template: HashMap<String, f64> = HashMap::new();
            for (tpl_name, &total_count) in tpl_group_count.iter() {
                if total_count > 0 {
                    let sum = tpl_util_weighted_sum.get(tpl_name).copied().unwrap_or(0.0);
                    utilization_by_template.insert(
                        tpl_name.clone(),
                        sum / (total_count as f64),
                    );
                }
            }

            let mut node_type_utilization: HashMap<NodeType, f64> = HashMap::new();
            for (nt, &avail) in node_type_slots_available.iter() {
                let used = node_type_slots_used.get(nt).copied().unwrap_or(0);
                let util = if avail > 0 {
                    100.0 * used as f64 / avail as f64
                } else {
                    0.0
                };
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

            let names: Vec<String> = templates.iter().map(|t| t.name.clone()).collect();
            println!("Completed combo: {:?}", names);
            (names, metrics)
        })
        .collect();

    results.par_sort_by(|a, b| a.1.score().partial_cmp(&b.1.score()).unwrap());
    results
}

/// Multi-graph version: sweep templates across a *set* of graphs,
/// aggregate metrics, save CSVs, and return the raw results.
/// This does NOT repack any graph; it just tunes templates.
pub fn run_template_sweep_multi(
    graphs: &[Vec<Box<dyn Node>>],
) -> Vec<(Vec<String>, PackingMetrics)> {
    
    println!("🔍 Starting Multi-Program Template Configuration Sweep...\n");
    
    let results = sweep_template_combinations_multi(graphs);

    println!("\n💾 Saving multi-graph sweep results to files...\n");
    
    // Use different filenames if you want to keep single-graph results too
    match save_results_to_file(&results, "packing_sweep_results_multi.txt") {
        Ok(_) => println!("✅ Saved detailed results to packing_sweep_results_multi.txt"),
        Err(e) => eprintln!("❌ Failed to save results to file: {}", e),
    }
    
    match save_results_to_csv(&results, "packing_sweep_results_multi.csv") {
        Ok(_) => println!("✅ Saved summary CSV to packing_sweep_results_multi.csv"),
        Err(e) => eprintln!("❌ Failed to save CSV: {}", e),
    }

    match save_detailed_csv(&results, "packing_sweep_results_multi_detailed.csv") {
        Ok(_) => println!("✅ Saved detailed CSV to packing_sweep_results_multi_detailed.csv"),
        Err(e) => eprintln!("❌ Failed to save detailed CSV: {}", e),
    }
    
    println!("\n🏆 TOP 10 CONFIGURATIONS (multi-graph):\n");
    for (rank, (template_names, metrics)) in results.iter().take(10).enumerate() {
        println!("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━");
        println!("Rank #{}: Score = {:.2}", rank + 1, -metrics.score());
        println!("Templates: {}", template_names.join(", "));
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
        .install(|| {
            // THIS runs inside the custom pool
            run_template_sweep_multi(graphs)
        })
}
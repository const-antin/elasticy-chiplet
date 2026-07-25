#[cfg(test)]
mod swiglu_tests {
	use std::collections::HashMap;
	use std::env;
	use std::fs;
	use std::path::PathBuf;

	use crate::hwsim::passes::{
		broadcast_to_tree::BroadcastToTreePass,
		downtiler::Downtiler,
		eager_merge_to_tree::EagerMergeToTreePass,
		exp_silu_pass::SiluToExpPass,
		exp_taylor_pass::ExpToTaylorPass,
		partition_to_tree::PartitionToTreePass,
		placer::{self, TileType},
		push_transpose::PushTranspose,
		reassemble_to_tree::ReassembleToTreePass,
	};
	use crate::simple_step_perf_parser::{
		build_fabric, ensure_port_safe, load_graph_before_downtile, run_packing,
		run_placement_with_fabric,
	};

	macro_rules! dfsim_test {
		($name:ident, $pb:expr) => {
			#[test]
			#[ignore]
			fn $name() {
				let module_path = module_path!();
				let qualified_module = module_path.split_once("::").map(|(_, rest)| rest).unwrap_or(module_path);
				let full_test_name = format!("{qualified_module}::{}", stringify!($name));
				$crate::full_system_tests::dfsim_example_pb(&full_test_name, $pb);
			}
		};
	}

	dfsim_test!(parse_full_decode_unstitched_swiglu_tile_d_32, "../examples/full_decode_unstitched/tile_d_32/full_swiglu_tile_d_32.pb");
	dfsim_test!(parse_full_decode_unstitched_swiglu_tile_d_512, "../examples/full_decode_unstitched/tile_d_512/full_swiglu_tile_d_512.pb");
	dfsim_test!(parse_simple_decode_unstitched_swiglu_tile_d_32, "../examples/simple_decode_unstitched/tile_d_32/swiglu_tile_d_32.pb");
	dfsim_test!(parse_simple_decode_unstitched_swiglu_tile_d_512, "../examples/simple_decode_unstitched/tile_d_512/swiglu_tile_d_512.pb");

	#[test]
	fn rustsim_instantiator_simple_tile_d_32() {
		let pb_path = "../examples/simple_decode_unstitched/tile_d_32/swiglu_tile_d_32.pb";
		rustsim_instantiator_test(pb_path, 20_000);
	}

	#[test]
	fn rustsim_instantiator_simple_tile_d_512() {
		let pb_path = "../examples/simple_decode_unstitched/tile_d_512/swiglu_tile_d_512.pb";
		rustsim_instantiator_test(pb_path, 20_000);
	}

	fn rustsim_instantiator_test(pb_path: &str, max_cycles: u64) {
		let pb_path_buf = PathBuf::from(pb_path);
		let stem = pb_path_buf
			.file_stem()
			.and_then(|s| s.to_str())
			.unwrap_or("example");
		let parent = pb_path_buf.parent().unwrap_or_else(|| std::path::Path::new("."));
		let out_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
			.join("target")
			.join("rustsim_instantiator_tests")
			.join(parent.file_name().and_then(|s| s.to_str()).unwrap_or("example"))
			.join(stem);
		fs::create_dir_all(&out_dir)
			.unwrap_or_else(|e| panic!("failed to create output directory {}: {}", out_dir.display(), e));

		// Step 1: Load and downtile the graph
		let hardware_tile_size = 16;
		let par_factor = 1;
		let nodes = load_graph_before_downtile(pb_path);
		let nodes = PushTranspose::push_transpose(nodes);
		let mut graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
		println!("Post-downtile: {} nodes", graph.len());

		// Step 2: Run transformation passes
		graph = SiluToExpPass::run(graph);
		graph = ExpToTaylorPass::run(graph);
		let max_fan = 3;
		graph = PartitionToTreePass::run(graph, max_fan);
		graph = ReassembleToTreePass::run(graph, max_fan);
		graph = EagerMergeToTreePass::run(graph, 2);
		graph = BroadcastToTreePass::run(graph, max_fan);
		println!("Post-passes: {} nodes", graph.len());

		// Step 3: Run packing pass
		let (nodes, packed_groups) = run_packing(graph);
		let n_packed = packed_groups.len();
		let safe_packed = ensure_port_safe(&nodes, packed_groups);
		println!(
			"Groups after port-safe splitting: {} (was {})",
			safe_packed.len(),
			n_packed
		);

		// Step 4: Extract placement problem and build fabric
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

		// Step 5: Run placement
		let output_name = out_dir.to_string_lossy().into_owned();
		let placement = run_placement_with_fabric(&output_name, &nodes, &safe_packed, Some(fabric));
		println!("Placement complete with {} groups", safe_packed.len());
		println!("Placement state: {:?}", placement.state.pos.len());

		// Step 6: Instantiate and run rustsim simulator with placement
		println!("Running rustsim simulator for {} cycles...", max_cycles);
		use crate::hwsim::elasticy::fabric_builder::simulate_fabric_traced;
		use crate::hwsim::elasticy::types::Location;

		// Convert placement result to HashMap<usize, Location>
		let mut placement_map = HashMap::new();
		for (group_idx, (x, y)) in placement.state.pos.iter() {
			placement_map.insert(*group_idx, Location { x: *x as u32, y: *y as u32 });
		}

		// Set up trace path
		let trace_path = out_dir.join(format!("{}_trace.json", stem));
		let trace_path_str = trace_path.to_string_lossy();

		// Pass the actual downtiled/packed nodes instead of reloading from protobuf
		let (cycles_run, stats) = simulate_fabric_traced(&nodes, &safe_packed, &placement_map, max_cycles, Some(&trace_path_str));
		println!("Simulator completed: {} cycles executed", cycles_run);
		println!("=== Simulation Statistics ===");
		println!("  Total flits: {}", stats.total_flits);
		println!("  Cycles run: {}", stats.cycles_run);
		if stats.cycles_run > 0 {
			println!("  Flits/cycle: {:.2}", stats.total_flits as f64 / stats.cycles_run as f64);
		}

		assert_eq!(cycles_run, max_cycles, "Expected to run {} cycles", max_cycles);
		println!("✓ Rustsim instantiator test passed");
	}
}

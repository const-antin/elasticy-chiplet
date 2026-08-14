pub mod attention;
pub mod composite;
pub mod layernorm;
pub mod moe;
pub mod mixtral_dynamic_tiling;
pub mod mixtral_static_tiling;
pub mod qwen_dynamic_tiling;
pub mod qwen_static_tiling;
pub mod full_stitched;
pub mod full_stitched_flashattn;
pub mod swiglu;

use std::{collections::HashMap, env, fs, path::PathBuf, process::Command};

use dam::simulation::ProgramBuilder;

use crate::hwsim::dot::graph_dot::DotGenerator;
use crate::hwsim::passes::placer::CgraFabric;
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
	run_packing, run_placement_with_fabric
};

fn tail(bytes: &[u8], max_len: usize) -> String {
	let start = bytes.len().saturating_sub(max_len);
	let prefix = if start > 0 { "...[truncated]...\n" } else { "" };
	format!("{prefix}{}", String::from_utf8_lossy(&bytes[start..]))
}

pub fn dfsim_example_pb(test_name: &str, pb_path: &str) {
	let pb_path = PathBuf::from(pb_path);
	let stem = pb_path
		.file_stem()
		.and_then(|s| s.to_str())
		.unwrap_or("example");
	let parent = pb_path.parent().unwrap_or_else(|| std::path::Path::new("."));
	let out_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
		.join("target")
		.join("step_graphs_nonparallel")
		.join(parent.file_name().and_then(|s| s.to_str()).unwrap_or("example"))
		.join(stem);

	if env::var_os("HWSIM_PARSE_GINA_DFSIM_CHILD").is_some() {
		parse_downtile_dfsim_and_emit_viz(pb_path.to_str().unwrap(), out_dir.to_str().unwrap(), 1,180);
		return;
	}

	let child_output = Command::new(env::current_exe().unwrap())
		.args([
			"--exact",
			test_name,
			"--ignored",
			"--nocapture",
			"--test-threads=1",
		])
		.env("HWSIM_PARSE_GINA_DFSIM_CHILD", "1")
		.output()
		.unwrap_or_else(|e| panic!("failed to spawn dfsim child for {}: {}", test_name, e));
	if !child_output.status.success() {
		panic!(
			"dfsim child for {test_name} failed with status {}\n--- child stdout (tail) ---\n{}\n--- child stderr ---\n{}",
			child_output.status,
			tail(&child_output.stdout, 8000),
			String::from_utf8_lossy(&child_output.stderr),
		);
	}
	if !String::from_utf8_lossy(&child_output.stdout).contains("running 1 test") {
		panic!(
			"dfsim child for {test_name} exited successfully but its `--exact` filter matched 0 tests \
			 (test_name must be the fully qualified module path); child stdout:\n{}",
			String::from_utf8_lossy(&child_output.stdout)
		);
	}

	let graph_json = out_dir.join("df_graph.json");
	if !graph_json.exists() {
		panic!(
			"dfsim child for {test_name} exited successfully but never produced {}\n--- child stdout (tail) ---\n{}\n--- child stderr ---\n{}",
			graph_json.display(),
			tail(&child_output.stdout, 4000),
			String::from_utf8_lossy(&child_output.stderr),
		);
	}

	let trace_path = out_dir.join("trace.jsonl");
	let viz_path = out_dir.join("viz.html");
	let py = env::var("PYTHON").unwrap_or_else(|_| "python3".into());
	let visualize_script = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tools").join("visualize_df_sim.py");
	let viz_output = Command::new(py)
		.arg(visualize_script)
		.arg("--graph")
		.arg(&graph_json)
		.arg("--trace")
		.arg(&trace_path)
		.arg("-o")
		.arg(&viz_path)
		.output()
		.unwrap_or_else(|e| panic!("failed to spawn df sim visualizer: {}", e));
	if !viz_output.status.success() {
		panic!(
			"df sim visualizer failed with status {}\n--- stdout ---\n{}\n--- stderr ---\n{}",
			viz_output.status,
			String::from_utf8_lossy(&viz_output.stdout),
			String::from_utf8_lossy(&viz_output.stderr),
		);
	}

	let open_status = Command::new("open")
		.arg(&viz_path)
		.status()
		.unwrap_or_else(|e| panic!("failed to open visualizer {}: {}", viz_path.display(), e));
	if !open_status.success() {
		panic!("opening visualizer failed with status {}", open_status);
	}
}

pub fn parse_downtile_dfsim_and_emit_viz(pb_path: &str, out_dir: &str, par_factor: usize, timeout_secs: u64) {
	let out_dir = PathBuf::from(out_dir);
	fs::create_dir_all(&out_dir)
		.unwrap_or_else(|e| panic!("failed to create output directory {}: {}", out_dir.display(), e));
	let nodes = load_graph_before_downtile(pb_path);
	let parsed_dot = out_dir.join("graph_parsed.dot");
	DotGenerator::write_dot_graph(&nodes, None, parsed_dot.to_str().unwrap(), false);

	let nodes = PushTranspose::push_transpose(nodes);

	let hardware_tile_size = 16;
	let mut graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
	let downtiled_dot = out_dir.join("graph_downtiled.dot");
	DotGenerator::write_dot_graph(&graph, None, downtiled_dot.to_str().unwrap(), false);

	let max_fan = 3;
	graph = PartitionToTreePass::run(graph, max_fan);
	graph = ReassembleToTreePass::run(graph, max_fan);
	graph = EagerMergeToTreePass::run(graph, 2);
	graph = BroadcastToTreePass::run(graph, max_fan);

	let graph_json = out_dir.join("df_graph.json");
	let trace_path = out_dir.join("trace.jsonl");

	env::set_var("HWSIM_DF_GRAPH_JSON", graph_json.to_string_lossy().as_ref());
	env::set_var("HWSIM_DF_TRACE", "jsonl");
	env::set_var("HWSIM_DF_TRACE_FILE", trace_path.to_string_lossy().as_ref());
	env::set_var("HWSIM_DF_SIM_TIMEOUT_SECS", timeout_secs.to_string());
	let _ = fs::OpenOptions::new()
		.create(true)
		.truncate(true)
		.write(true)
		.open(&trace_path);

	let reader_hex_base_dir = PathBuf::from(pb_path).parent().map(|p| p.to_path_buf());
	let cfg = PrepackDfSimConfig {
		reader_hex_base_dir,
		hardware_tile_size: Some(hardware_tile_size),
		..Default::default()
	};
	let mut pb = ProgramBuilder::default();
	attach_prepack_df_simulation(&mut pb, &graph, cfg)
		.unwrap_or_else(|e| panic!("dfsim attach failed for {}: {}", pb_path, e));
	run_prepack_df_simulation(pb)
		.unwrap_or_else(|e| panic!("dfsim run failed for {}: {:?}", pb_path, e));
	env::remove_var("HWSIM_DF_GRAPH_JSON");
	env::remove_var("HWSIM_DF_TRACE");
	env::remove_var("HWSIM_DF_TRACE_FILE");
	env::remove_var("HWSIM_DF_SIM_TIMEOUT_SECS");
}

pub fn pnr_codegen_example_pb(pb_path: &str) {
	let pb_path_buf = PathBuf::from(pb_path);
	let stem = pb_path_buf
		.file_stem()
		.and_then(|s| s.to_str())
		.unwrap_or("example");
	let parent = pb_path_buf.parent().unwrap_or_else(|| std::path::Path::new("."));
	let out_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
		.join("target")
		.join("step_graphs_nonparallel")
		.join(parent.file_name().and_then(|s| s.to_str()).unwrap_or("example"))
		.join(stem);
	fs::create_dir_all(&out_dir)
		.unwrap_or_else(|e| panic!("failed to create output directory {}: {}", out_dir.display(), e));
	let output_name = out_dir.to_string_lossy().into_owned();

	let hardware_tile_size = 16;
	let par_factor = 1;

	let nodes = load_graph_before_downtile(pb_path);
	let nodes = PushTranspose::push_transpose(nodes);
	let mut graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
	println!("Post-downtile: {} nodes", graph.len());

	graph = SiluToExpPass::run(graph);
	graph = ExpToTaylorPass::run(graph);
	let max_fan = 3;
	graph = PartitionToTreePass::run(graph, max_fan);
	graph = ReassembleToTreePass::run(graph, max_fan);
	graph = EagerMergeToTreePass::run(graph, 2);
	graph = BroadcastToTreePass::run(graph, max_fan);
	println!("Post-passes: {} nodes", graph.len());

	let (nodes, packed_groups) = run_packing(graph);
	let n_packed = packed_groups.len();
	let safe_packed = ensure_port_safe(&nodes, packed_groups);
	println!(
		"Groups after port-safe splitting: {} (was {})",
		safe_packed.len(),
		n_packed
	);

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

	let placement = run_placement_with_fabric(&output_name, &nodes, &safe_packed, Some(fabric));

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


pub fn pb_to_rustsim(pb_path: &str, max_cycles: u64, fabric: Option<CgraFabric>) {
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
		// `SelectGen`/`MetaDataGen` stream a table read from the sidecar
		// `{file_path_id}.hex` beside the protobuf -- the same files dfsim
		// resolves through `PrepackDfSimConfig::reader_hex_base_dir`.
		if let Some(dir) = pb_path_buf.parent() {
			std::env::set_var("HWSIM_READER_HEX_DIR", dir);
		}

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

		let fabric = fabric.or_else(|| Some(
			{
				let mut demand: HashMap<TileType, usize> = HashMap::new();
				for g in &groups {
					*demand.entry(g.tile_type).or_insert(0) += 1;
				}
				let fabric = build_fabric(&demand);
				println!("=== Tile utilization ({} groups) ===", groups.len());
				let capacity = fabric.type_counts();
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
				fabric
			}));

		// Step 5: Run placement
		let output_name = out_dir.to_string_lossy().into_owned();
		let placement = run_placement_with_fabric(&output_name, &nodes, &safe_packed, fabric);
		println!("Placement complete with {} groups", safe_packed.len());
		println!("Placement state: {:?}", placement.state.pos.len());

		// Step 6: Instantiate and run rustsim simulator with placement.
		// `HWSIM_MAX_CYCLES` overrides the budget so a stall can be told apart
		// from "needed longer" without editing the test.
		let max_cycles = std::env::var("HWSIM_MAX_CYCLES")
			.ok()
			.and_then(|s| s.parse::<u64>().ok())
			.unwrap_or(max_cycles);
		println!("Running rustsim simulator for {} cycles...", max_cycles);
		use crate::hwsim::elasticy::fabric_builder::simulate_fabric_traced;
		use crate::hwsim::elasticy::types::Location;

		// Convert placement result to HashMap<usize, Location>.
		// `PlacementState::pos` is keyed group_id -> (row, col), and a fabric
		// `Location` is (x = column, y = row) -- the BSV backend does the same
		// swap (`packed_codegen.rs` emits `Location{ x: dcol, y: drow }`).
		// Feeding (row, col) straight in as (x, y) transposes the placement, so
		// every hop count the placer minimised comes out mirrored here.
		let mut placement_map = HashMap::new();
		for (group_idx, (row, col)) in placement.state.pos.iter() {
			placement_map.insert(*group_idx, Location { x: *col as u32, y: *row as u32 });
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

		// `cycles_run` is now the number of cycles actually simulated, so a
		// design that drains early reports its real latency instead of echoing
		// the budget back. Finishing *before* the budget is the good outcome.
		assert!(
			cycles_run <= max_cycles,
			"ran {} cycles, budget was {}",
			cycles_run,
			max_cycles
		);
		assert!(
			cycles_run < max_cycles,
			"design never drained within {} cycles -- it stalled rather than finished",
			max_cycles
		);

		// Traffic floor: a design that only carries its own config bursts is not
		// running. Measured at ~900 flits for this graph when nothing else moved,
		// versus ~64k for a healthy run -- so this catches "silently does
		// nothing" without being a brittle golden number.
		let flits_per_cycle = stats.total_flits as f64 / stats.cycles_run.max(1) as f64;
		assert!(
			stats.total_flits > 5_000,
			"fabric carried only {} flits in {} cycles -- that is config traffic, \
			 not a running design",
			stats.total_flits,
			stats.cycles_run
		);
		assert!(
			flits_per_cycle > 0.5,
			"fabric averaged {:.3} flits/cycle -- the design stalled early",
			flits_per_cycle
		);
		println!("✓ Rustsim instantiator test passed");
	}

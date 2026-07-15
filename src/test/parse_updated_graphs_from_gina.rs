#[cfg(test)]
mod parse_updated_graphs_from_gina {
	use std::{collections::HashMap, env, fs, path::PathBuf, process::Command};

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

	/// Keeps only the last `max_len` bytes of a byte stream, decoding lossily so a
	/// truncation cut mid-codepoint can't panic. Used to bound how much child
	/// stdout we inline into a panic message.
	fn tail(bytes: &[u8], max_len: usize) -> String {
		let start = bytes.len().saturating_sub(max_len);
		let prefix = if start > 0 { "...[truncated]...\n" } else { "" };
		format!("{prefix}{}", String::from_utf8_lossy(&bytes[start..]))
	}

	fn dfsim_example_pb(test_name: &str, pb_path: &str) {
		let pb_path = PathBuf::from(pb_path);
		let stem = pb_path
			.file_stem()
			.and_then(|s| s.to_str())
			.unwrap_or("example");
		let parent = pb_path.parent().unwrap_or_else(|| std::path::Path::new("."));
		let out_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
			.join("target")
			.join("parse_updated_graphs_from_gina")
			.join(parent.file_name().and_then(|s| s.to_str()).unwrap_or("example"))
			.join(stem);

		if env::var_os("HWSIM_PARSE_GINA_DFSIM_CHILD").is_some() {
			parse_downtile_dfsim_and_emit_viz(pb_path.to_str().unwrap(), out_dir.to_str().unwrap(), 1,180);
			return;
		}

		// Runs the simulation in a fresh process because run_prepack_df_simulation's
		// timeout watchdog can call std::process::exit() to force-quit a simulation
		// that never terminates on its own; that must not take the whole test binary
		// down with it. `test_name` has to be the *fully qualified* path (module::
		// ...::fn) or `--exact` silently matches zero tests: the child then reports
		// "0 passed; 0 failed" (a successful exit status) without ever calling
		// parse_downtile_dfsim_and_emit_viz, so df_graph.json never gets written.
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

		// Gina can emit non-transposed matmuls again; normalize them to MatmulT
		// (flipping the feeding AddressReader/AddressReaderRef to a transposed
		// physical read) before downtiling, which only supports MatmulT.
		let nodes = PushTranspose::push_transpose(nodes);

		let hardware_tile_size = 16;
		let graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
		let downtiled_dot = out_dir.join("graph_downtiled.dot");
		DotGenerator::write_dot_graph(&graph, None, downtiled_dot.to_str().unwrap(), false);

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

	macro_rules! dfsim_test {
		($name:ident, $pb:expr) => {
			#[test]
			#[ignore]
			fn $name() {
				// `--exact` needs the fully qualified test path, not the bare fn name:
				// this module is nested (mod parse_updated_graphs_from_gina declared via
				// #[path] in lib.rs also contains `mod parse_updated_graphs_from_gina { .. }`
				// here), and module_path!() includes the crate name as its first segment,
				// which cargo test's own naming strips.
				let module_path = module_path!();
				let qualified_module = module_path.split_once("::").map(|(_, rest)| rest).unwrap_or(module_path);
				let full_test_name = format!("{qualified_module}::{}", stringify!($name));
				dfsim_example_pb(&full_test_name, $pb);
			}
		};
	}

	dfsim_test!(parse_full_decode_stitched_tile_d_32, "../examples/full_decode_stitched/tile_d_32/full_decoder_tile_d_32.pb");
	dfsim_test!(parse_full_decode_stitched_tile_d_512, "../examples/full_decode_stitched/tile_d_512/full_decoder_tile_d_512.pb");
	dfsim_test!(parse_full_decode_unstitched_attention_tile_d_32, "../examples/full_decode_unstitched/tile_d_32/full_attention_tile_d_32.pb");
	dfsim_test!(parse_full_decode_unstitched_swiglu_tile_d_32, "../examples/full_decode_unstitched/tile_d_32/full_swiglu_tile_d_32.pb");
	dfsim_test!(parse_full_decode_unstitched_layernorm_first_two_tile_d_32, "../examples/full_decode_unstitched/tile_d_32/layernorm_first_two_tile_d_32.pb");
	dfsim_test!(parse_full_decode_unstitched_attention_tile_d_512, "../examples/full_decode_unstitched/tile_d_512/full_attention_tile_d_512.pb");
	dfsim_test!(parse_full_decode_unstitched_swiglu_tile_d_512, "../examples/full_decode_unstitched/tile_d_512/full_swiglu_tile_d_512.pb");
	dfsim_test!(parse_full_decode_unstitched_layernorm_first_two_tile_d_512, "../examples/full_decode_unstitched/tile_d_512/layernorm_first_two_tile_d_512.pb");
	dfsim_test!(parse_simple_decode_unstitched_attention_layernorm_tile_d_32, "../examples/simple_decode_unstitched/tile_d_32/attention_layernorm_tile_d_32.pb");
	dfsim_test!(parse_simple_decode_unstitched_swiglu_tile_d_32, "../examples/simple_decode_unstitched/tile_d_32/swiglu_tile_d_32.pb");
	dfsim_test!(parse_simple_decode_unstitched_attention_layernorm_tile_d_512, "../examples/simple_decode_unstitched/tile_d_512/attention_layernorm_tile_d_512.pb");
	dfsim_test!(parse_simple_decode_unstitched_swiglu_tile_d_512, "../examples/simple_decode_unstitched/tile_d_512/swiglu_tile_d_512.pb");

	/// For every Gina example that still contains a non-transposed `Operation::Matmul`,
	/// confirms `PushTranspose::push_transpose` rewrites it to `MatmulT` and flips the
	/// feeding `AddressReader`/`AddressReaderRef` to a transposed physical read (with
	/// its tile dims swapped), matching what `Downtiler` (which panics on plain `Matmul`)
	/// expects downstream.
	#[test]
	fn push_transpose_rewrites_matmul_and_flips_address_readers() {
		use crate::hwsim::graph::function::Operation;
		use crate::hwsim::graph::nodes::{AddressReader, AddressReaderRef, Map, Node};
		use crate::hwsim::graph::tile::SymTileDim;

		let example_paths = [
			"../examples/full_decode_stitched/tile_d_32/full_decoder_tile_d_32.pb",
			"../examples/full_decode_stitched/tile_d_512/full_decoder_tile_d_512.pb",
			"../examples/full_decode_unstitched/tile_d_32/full_attention_tile_d_32.pb",
			"../examples/full_decode_unstitched/tile_d_32/full_swiglu_tile_d_32.pb",
			"../examples/full_decode_unstitched/tile_d_32/layernorm_first_two_tile_d_32.pb",
			"../examples/full_decode_unstitched/tile_d_512/full_attention_tile_d_512.pb",
			"../examples/full_decode_unstitched/tile_d_512/full_swiglu_tile_d_512.pb",
			"../examples/full_decode_unstitched/tile_d_512/layernorm_first_two_tile_d_512.pb",
			"../examples/simple_decode_unstitched/tile_d_32/attention_layernorm_tile_d_32.pb",
			"../examples/simple_decode_unstitched/tile_d_32/swiglu_tile_d_32.pb",
			"../examples/simple_decode_unstitched/tile_d_512/attention_layernorm_tile_d_512.pb",
			"../examples/simple_decode_unstitched/tile_d_512/swiglu_tile_d_512.pb",
		];

		fn count_matmuls(nodes: &[Box<dyn Node>]) -> (usize, usize) {
			let mut plain = 0;
			let mut transposed = 0;
			for n in nodes {
				if let Some(map) = n.as_any().downcast_ref::<Map>() {
					if let Some((op, _)) = map.func.operations.first() {
						match op {
							Operation::Matmul(_, _) => plain += 1,
							Operation::MatmulT(_, _) => transposed += 1,
							_ => {}
						}
					}
				}
			}
			(plain, transposed)
		}

		fn address_reader_states(
			nodes: &[Box<dyn Node>],
		) -> std::collections::HashMap<usize, (bool, Option<[SymTileDim; 2]>)> {
			nodes
				.iter()
				.filter_map(|n| {
					if let Some(ar) = n.as_any().downcast_ref::<AddressReader>() {
						Some((ar.id, (ar.transposed_read, ar.tile_size.clone())))
					} else if let Some(arr) = n.as_any().downcast_ref::<AddressReaderRef>() {
						Some((arr.id, (arr.transposed_read, arr.tile_size.clone())))
					} else {
						None
					}
				})
				.collect()
		}

		let mut exercised_a_flip = false;

		for path in example_paths {
			let nodes = load_graph_before_downtile(path);
			let (plain_before, transposed_before) = count_matmuls(&nodes);
			if plain_before == 0 {
				println!("{path}: no non-transposed matmuls, push_transpose is a no-op here");
				continue;
			}

			let before = address_reader_states(&nodes);
			let nodes = PushTranspose::push_transpose(nodes);
			let (plain_after, transposed_after) = count_matmuls(&nodes);
			let after = address_reader_states(&nodes);

			assert_eq!(plain_after, 0, "{path}: a plain Matmul survived push_transpose");
			assert_eq!(
				transposed_after,
				transposed_before + plain_before,
				"{path}: every plain Matmul should have become MatmulT"
			);

			let flipped: Vec<(usize, Option<[SymTileDim; 2]>)> = before
				.iter()
				.filter_map(|(id, (was_transposed, old_tile))| {
					if *was_transposed {
						return None;
					}
					let is_now_transposed =
						after.get(id).map(|(now, _)| *now).unwrap_or(false);
					is_now_transposed.then(|| (*id, old_tile.clone()))
				})
				.collect();
			assert!(
				!flipped.is_empty(),
				"{path}: {plain_before} plain matmul(s) rewritten, but no address reader was flipped to a transposed read"
			);
			for (id, old_tile) in &flipped {
				let new_tile = &after[id].1;
				let expected_new_tile = old_tile.as_ref().map(|t| [t[1].clone(), t[0].clone()]);
				assert_eq!(
					new_tile, &expected_new_tile,
					"{path}: address reader {id} flipped transposed_read but its tile dims were not positionally swapped"
				);
				println!(
					"{path}: address reader {id} tile_size {:?} -> {:?} (transposed_read: false -> true)",
					old_tile, new_tile
				);
			}
			exercised_a_flip = true;
		}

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

#[cfg(test)]
mod swiglu_tests {
	use std::collections::HashMap;
	use std::env;
	use std::fs;
	use std::path::PathBuf;

	use crate::hwsim::passes::placer::default_fabric;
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
use crate::test::step_graphs::nonparallel::pb_to_rustsim;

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
		pb_to_rustsim(pb_path, 20_000, Some(placer::default_fabric()));
	}

	#[test]
	fn rustsim_instantiator_simple_tile_d_512() {
		let pb_path = "../examples/simple_decode_unstitched/tile_d_512/swiglu_tile_d_512.pb";
		pb_to_rustsim(pb_path, 20_000, Some(placer::default_fabric()));
	}
}

#[cfg(test)]
mod attention_tests {
	use crate::{hwsim::passes::placer, test::step_graphs::nonparallel::pb_to_rustsim};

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

	dfsim_test!(parse_full_decode_unstitched_attention_tile_d_32, "../examples/full_decode_unstitched/tile_d_32/full_attention_tile_d_32.pb");
	dfsim_test!(parse_full_decode_unstitched_attention_tile_d_512, "../examples/full_decode_unstitched/tile_d_512/full_attention_tile_d_512.pb");
	dfsim_test!(parse_simple_decode_unstitched_attention_layernorm_tile_d_32, "../examples/simple_decode_unstitched/tile_d_32/attention_layernorm_tile_d_32.pb");
	dfsim_test!(parse_simple_decode_unstitched_attention_layernorm_tile_d_512, "../examples/simple_decode_unstitched/tile_d_512/attention_layernorm_tile_d_512.pb");

	#[test]
	fn rustsim_instantiator_simple_tile_d_32() {
		let pb_path = "../examples/simple_decode_unstitched/tile_d_32/attention_layernorm_tile_d_32.pb";
		pb_to_rustsim(pb_path, 20_000, Some(placer::default_fabric()));
	}

	#[test]
	fn rustsim_instantiator_simple_tile_d_512() {
		let pb_path = "../examples/simple_decode_unstitched/tile_d_512/attention_layernorm_tile_d_512.pb";
		pb_to_rustsim(pb_path, 20_000, Some(placer::default_fabric()));
	}

	#[test]
	fn rustsim_instantiator_full_tile_d_32() {
		let pb_path = "../examples/full_decode_unstitched/tile_d_32/full_attention_tile_d_32.pb";
		pb_to_rustsim(pb_path, 20_000, Some(placer::default_fabric()));
	}
}

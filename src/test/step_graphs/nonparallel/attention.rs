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

	/// Auto-sizes the fabric (`None`) rather than pinning `default_fabric()`,
	/// as `moe.rs` already does. Full decode attention packs into 46 PMU
	/// groups and the default 9x10 fabric only has 36 tiles of that type, so
	/// placement asserts out before the simulator ever runs. Nothing about the
	/// design is wrong -- given a fabric that fits, it drains in ~18k cycles --
	/// it simply does not fit the default one.
	#[test]
	fn rustsim_instantiator_full_tile_d_32() {
		let pb_path = "../examples/full_decode_unstitched/tile_d_32/full_attention_tile_d_32.pb";
		pb_to_rustsim(pb_path, 20_000, None);
	}

	/// Auto-sized fabric for the same capacity reason as
	/// `rustsim_instantiator_full_tile_d_32`.
	///
	/// Currently stalls at 49/71 groups drained: dfsim runs this graph to
	/// completion, but on the fabric four edges never carry their `end` flag
	/// -- `g48:p0->g49:p2` and `g48:p2->g50:p0` (last traffic ~tick 9.5k) and
	/// the `g68:p0->g68:p1->g69:p1` chain (dead by ~tick 1.9k). The reported
	/// frontier is `g49 'PMU_3META_COMPUTE'` with both its producers (46, 48)
	/// already finished. Distinct from the `tile_d_32` stall, which breaks at
	/// group 29 instead.
	#[test]
	fn rustsim_instantiator_full_tile_d_512() {
		let pb_path = "../examples/full_decode_unstitched/tile_d_512/full_attention_tile_d_512.pb";
		pb_to_rustsim(pb_path, 20_000, None);
	}
}

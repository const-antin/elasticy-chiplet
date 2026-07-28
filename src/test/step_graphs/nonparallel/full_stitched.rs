#[cfg(test)]
mod stitched_tests {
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

	dfsim_test!(parse_full_decode_stitched_tile_d_32, "../examples/full_decode_stitched/tile_d_32/full_decoder_tile_d_32.pb");
	dfsim_test!(parse_full_decode_stitched_tile_d_512, "../examples/full_decode_stitched/tile_d_512/full_decoder_tile_d_512.pb");

	/// Auto-sizes the fabric (`None`): the stitched decoder is far bigger than
	/// the 9x10 `default_fabric()`, so pinning it would fail in placement
	/// before the simulator ran.
	///
	/// Budget is 60k rather than 20k: this graph drains in ~29k cycles. It
	/// used to deadlock on every placement (11-67 of 110 groups) until
	/// `params::GROUP_RECV_DEPTH` stopped a stalled join from backpressuring
	/// the shared mesh.
	#[test]
	fn rustsim_instantiator_full_decode_stitched_tile_d_32() {
		let pb_path = "../examples/full_decode_stitched/tile_d_32/full_decoder_tile_d_32.pb";
		pb_to_rustsim(pb_path, 60_000, None);
	}

	/// Same 60k budget and the same reason as the `tile_d_32` variant above.
	#[test]
	fn rustsim_instantiator_full_decode_stitched_tile_d_512() {
		let pb_path = "../examples/full_decode_stitched/tile_d_512/full_decoder_tile_d_512.pb";
		pb_to_rustsim(pb_path, 60_000, None);
	}
}

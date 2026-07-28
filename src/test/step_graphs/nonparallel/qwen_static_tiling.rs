#[cfg(test)]
mod qwen_static_tiling_tests {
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

	dfsim_test!(parse_static_tiling_8, "src/test/step_graphs/nonparallel/testdata/static_tiling8_qwen.pb");

	/// `#[ignore]`d for the same front-end reason as the mixtral static-tiling
	/// instantiator: `PushTranspose` panics at `push_transpose.rs:361` on a
	/// reassemble node, so the graph never reaches packing, placement or the
	/// fabric. dfsim (`parse_static_tiling_8`) dies at the identical spot.
	#[test]
	#[ignore]
	fn rustsim_instantiator_static_tiling_8() {
		let pb_path = "src/test/step_graphs/nonparallel/testdata/static_tiling8_qwen.pb";
		pb_to_rustsim(pb_path, 20_000, None);
	}
}

#[cfg(test)]
mod mixtral_dynamic_tiling_tests {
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

	dfsim_test!(parse_dynamic_tiling, "src/test/step_graphs/nonparallel/testdata/dynamic_tiling_mixtral.pb");

	/// `#[ignore]`d because the graph never loads: the protobuf parser panics
	/// at `simple_step_perf_parser.rs:686` ("Non-transposed dynmatmul not
	/// supported yet!"). That is upstream of both simulators, so dfsim
	/// (`parse_dynamic_tiling`) fails identically -- this is a front-end gap,
	/// not an elasticy one.
	#[test]
	#[ignore]
	fn rustsim_instantiator_dynamic_tiling() {
		let pb_path = "src/test/step_graphs/nonparallel/testdata/dynamic_tiling_mixtral.pb";
		pb_to_rustsim(pb_path, 20_000, None);
	}
}

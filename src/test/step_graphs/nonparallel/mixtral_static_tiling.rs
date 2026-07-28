#[cfg(test)]
mod mixtral_static_tiling_tests {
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

	dfsim_test!(parse_static_tiling_16, "src/test/step_graphs/nonparallel/testdata/static_tiling16_mixtral.pb");

	/// `#[ignore]`d because this graph does not survive the shared front-end
	/// yet, not because of anything in the fabric: `PushTranspose` hits a
	/// reassemble node and panics at `push_transpose.rs:361`
	/// ("Push_transpose is not implemented for a reassemble node yet."). The
	/// dfsim path (`parse_static_tiling_16`) fails at exactly the same place,
	/// so neither simulator has ever seen this design. Un-ignore once
	/// `PushTranspose` handles reassemble.
	#[test]
	#[ignore]
	fn rustsim_instantiator_static_tiling_16() {
		let pb_path = "src/test/step_graphs/nonparallel/testdata/static_tiling16_mixtral.pb";
		pb_to_rustsim(pb_path, 20_000, None);
	}
}

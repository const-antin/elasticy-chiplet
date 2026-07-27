#[cfg(test)]
mod moe_tests {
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

	dfsim_test!(parse_moe_timeshare, "src/test/step_graphs/nonparallel/testdata/moe_timeshare/moe_timeshare.pb");

	#[test]
	fn rustsim_instantiator_moe_timeshare() {
		let pb_path = "src/test/step_graphs/nonparallel/testdata/moe_timeshare/moe_timeshare.pb";
		// `None` sizes the fabric to the design's demand. moe_timeshare needs 71
		// CU tiles; the 9x10 `default_fabric()` has 16, so it cannot be placed
		// there at all.
		pb_to_rustsim(pb_path, 20_000, None);
	}
}

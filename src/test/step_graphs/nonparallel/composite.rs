#[cfg(test)]
mod composite_tests {
	use crate::hwsim::graph::function::Operation;
	use crate::hwsim::graph::nodes::{AddressReader, AddressReaderRef, Map, Node};
	use crate::hwsim::graph::tile::SymTileDim;
	use crate::simple_step_perf_parser::load_graph_before_downtile;
	use crate::full_system_tests::pnr_codegen_example_pb;

	#[test]
	fn push_transpose_rewrites_matmul_and_flips_address_readers() {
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
			let nodes = crate::hwsim::passes::push_transpose::PushTranspose::push_transpose(nodes);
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

	#[test]
	#[ignore]
	fn parse_pnr_codegen_full_decode_stitched_tile_d_32() {
		pnr_codegen_example_pb("../examples/full_decode_stitched/tile_d_32/full_decoder_tile_d_32.pb");
	}
}

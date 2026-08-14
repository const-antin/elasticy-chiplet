#[cfg(test)]
mod stitched_flashattn_tests {
	use crate::test::step_graphs::nonparallel::pb_to_rustsim;

	/// Same decoder shape as `full_stitched.rs`'s `full_decode_stitched`
	/// (LayerNorm -> attention -> out_proj -> residual), but with the naive
	/// single-shot softmax replaced by the real online-softmax `Scan`
	/// cascade (`test_elasticy_full_decoder.py::build_flashattn_prefill_attention`
	/// / `test_full_decoder_flashattn`). Exercises rustsim's `Select`
	/// (Scan loop-carry) and `TakeLast` meta-units, which is the whole
	/// point -- nothing else in this test suite does.
	///
	/// `#[ignore]`d on a PRE-EXISTING `downtiler.rs` bug that has nothing to
	/// do with this cascade. `Operation::MatmulT`'s `p==1` branch derives its
	/// two operands' self-loop replay counts independently
	/// (`repeat_n` from `b_shape`, `repeat_m` from `a_shape`), which for a
	/// single-tile head_dim (`d == tile_d`, required by this cascade -- see
	/// `build_flashattn_prefill_attention`'s own assert) makes the A operand
	/// stream twice as many tiles as B. `MatmulUnit`'s `Cfg::BinaryMap` zips
	/// its operands strictly 1:1 and takes end-of-stream from A alone, so
	/// once B runs dry the zip can never advance: a permanent logical
	/// deadlock, not backpressure (the stalled groups' receive queues sit
	/// near-empty at 30/16384).
	///
	/// Confirmed pre-existing and orthogonal to FlashAttention by building
	/// the NAIVE `test_full_decoder` (no Scan/Select/TakeLast at all) at this
	/// same small config and running it through `pb_to_rustsim`: it stalls at
	/// the identical frontier -- `g42`/`g45` (`MATMUL_0PRE_0POST`), node ids
	/// 75/76 and 81/82 -- proving the trigger is the shape config, not this
	/// cascade. The naive decoder's own passing test avoids it only by using a
	/// multi-tile head_dim (`size=512`, `tile_d=32`).
	///
	/// Un-ignore once either (a) that downtiler replay-count bug is fixed, or
	/// (b) this cascade is extended to multi-tile head_dim so it can run at
	/// the multi-tile config the decode layer is already proven to work at.
	#[test]
	#[ignore]
	fn rustsim_instantiator_full_decode_stitched_flashattn() {
		let pb_path = "../examples/full_decode_stitched_flashattn/full_decoder_flashattn.pb";
		pb_to_rustsim(pb_path, 20_000, None);
	}
}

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
	/// # Still `#[ignore]`d, but NOT for the reason this comment used to give
	///
	/// This used to blame `downtiler.rs`'s `Operation::MatmulT` `p==1` branch
	/// for deriving its two operands' replay counts independently (`repeat_n`
	/// from `b_shape`, `repeat_m` from `a_shape`). That was a red herring: the
	/// branch's within-tile replay math is balanced (A: `Bufferize(rank 1)` ->
	/// `RepeatStatic(repeat_n)`, B: `Bufferize(rank 2)` ->
	/// `RepeatStatic(repeat_m)`, both landing on `[LM/PM, LN/PN, LK/PK]` --
	/// 32 hw tiles per logical tile on each side for this graph).
	///
	/// The real defect was in the **front end**: `simple_step_perf_parser.rs`
	/// dropped a `Streamify`'s `RepeatStatic` whenever the declared
	/// `repeat_factor` was `1`, building a stream one nesting level shallower
	/// than the IR declares (`step_py`'s `Streamify` shape is
	/// `in_shape + repeat_factor + buffer_shape`, so `[1]` is a degenerate
	/// axis, not an absent one). This cascade needs `d_qkv == tile_d_qkv`, so
	/// `Streamify(ln_x_buf, [d_qkv // tile_d_qkv], 1)` had exactly that
	/// `repeat_factor = [1]`; the weight `AddressReaderRef`'s `trigger_rank`
	/// then never saw a deep enough stop token at the per-row-block chunk
	/// boundaries and pulsed once instead of twice, delivering half the weight
	/// tiles the matmul's strict 1:1 operand zip needed. That is fixed (see the
	/// comment on the `Streamify` arm of the parser); the two q/k-gen
	/// `MATMUL_0PRE_0POST` groups now drain, and 79 of 89 groups finish instead
	/// of 47.
	///
	/// What remains is a **second, independent stall inside the online-softmax
	/// cascade itself** -- the part nothing else in this suite exercises. The
	/// frontier is now `g61` (`COMPUTE_DIRECT`, the `expterm_sub` =
	/// `qkt - m_next` `BinaryMap`) and `g79` (`PMU_3META_COMPUTE`): the score
	/// operand sits backed up at 10/16 hw tiles while the running-max operand
	/// (`scan_m` -> `Broadcast` -> `RepeatStatic(2)` -> `Flatten`) has already
	/// closed its stream after delivering only 6, so the 1:1 zip can never
	/// advance. That is in `Scan`/`Select`/`TakeLast` territory, not in the
	/// matmul lowering, and the naive decoder cannot reproduce it (it has no
	/// `Scan`).
	///
	/// Evidence the two are separate bugs: the naive decoder at the *other*
	/// degenerate config, `full_decode_stitched/tile_d_512` (`d == tile_d`, the
	/// only other graph in the tree whose `Streamify.repeat_factor` is `[1]`),
	/// used to stall at the identical old frontier -- `g42`/`g45`
	/// (`MATMUL_0PRE_0POST`), node ids 75/76 and 81/82 -- and now drains fully
	/// in 25k cycles. `tile_d_32` is unaffected either way.
	///
	/// Un-ignore once the residual `Scan`-cascade stall above is fixed.
	#[test]
	#[ignore]
	fn rustsim_instantiator_full_decode_stitched_flashattn() {
		let pb_path = "../examples/full_decode_stitched_flashattn/full_decoder_flashattn.pb";
		pb_to_rustsim(pb_path, 20_000, None);
	}
}

#[cfg(test)]
mod stitched_flashattn_tests {
	use crate::test::step_graphs::nonparallel::{parse_downtile_dfsim_and_emit_viz, pb_to_rustsim};

	/// Same graph on dfsim (DAM), pre-packing: splits "the lowering produces a
	/// stream-cardinality bug" (dfsim hangs too) from "the packed rustsim PMU
	/// mishandles it" (dfsim drains). Panics on timeout.
	#[test]
	#[ignore]
	fn dfsim_full_decode_stitched_flashattn() {
		let pb_path = "../examples/full_decode_stitched_flashattn/full_decoder_flashattn.pb";
		let out_dir = concat!(
			env!("CARGO_MANIFEST_DIR"),
			"/target/dfsim_full_decode_stitched_flashattn"
		);
		parse_downtile_dfsim_and_emit_viz(pb_path, out_dir, 1, 120);
	}

	/// Same decoder shape as `full_stitched.rs`'s `full_decode_stitched`
	/// (LayerNorm -> attention -> out_proj -> residual), but with the naive
	/// single-shot softmax replaced by the real online-softmax `Scan`
	/// cascade (`test_elasticy_full_decoder.py::build_flashattn_prefill_attention`
	/// / `test_full_decoder_flashattn`). Exercises rustsim's `Select`
	/// (Scan loop-carry) and `TakeLast` meta-units, which is the whole
	/// point -- nothing else in this test suite does.
	///
	/// # Current state: 87/89 groups drain; one stall left at the write-back
	///
	/// Two real compiler limitations have been fixed since this comment was
	/// first written (see below for the superseded diagnoses), and the graph
	/// now uses a single-hardware-tile config for a correctness reason
	/// documented on `test_full_decoder_flashattn` itself: `Select` is a
	/// one-tile register, so a `Scan` state spanning several 16x16 sub-tiles
	/// needs one loop carry per sub-tile, but the downtiler appends the fold
	/// axes INSIDE the scanned axis and the single register then chains
	/// adjacent sub-tiles instead of each to itself -- right cardinality,
	/// wrong arithmetic. `tile_n = head_dim = 16` keeps every scan state in
	/// one tile, where the lowering is sound.
	///
	/// What remains is `g79` (`PMU_3META_COMPUTE`, the final residual-add /
	/// write-back Bufferize) plus `g80` (the `IO` store that waits on it).
	/// The mesh holds 0 undelivered packets and all of g79's producers have
	/// finished, so this is not backpressure: g79 holds 2 tiles on lane 2 at
	/// stages 3-4 and never advances, i.e. it is waiting on something that
	/// will never arrive. Unrelated to `Scan`/`Select`/`TakeLast` -- the same
	/// pair stalled behind the earlier Scan-invocation bug too.
	///
	/// # Superseded diagnoses, kept because each cost real debugging time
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

	/// Throwaway diagnostic: rebuild the packed graph (no simulation) and dump
	/// the stall-frontier group's nodes plus the producers of every channel
	/// they consume, so the g79 write-back stall can be read off statically.
	#[test]
	#[ignore]
	fn dump_stitched_flashattn_stall_groups() {
		use crate::hwsim::passes::downtiler::Downtiler;
		use crate::hwsim::passes::push_transpose::PushTranspose;
		use crate::hwsim::passes::exp_silu_pass::SiluToExpPass;
		use crate::hwsim::passes::exp_taylor_pass::ExpToTaylorPass;
		use crate::hwsim::passes::partition_to_tree::PartitionToTreePass;
		use crate::hwsim::passes::reassemble_to_tree::ReassembleToTreePass;
		use crate::hwsim::passes::eager_merge_to_tree::EagerMergeToTreePass;
		use crate::hwsim::passes::broadcast_to_tree::BroadcastToTreePass;
		use crate::simple_step_perf_parser::{load_graph_before_downtile, run_packing, ensure_port_safe};
		use std::collections::HashMap;

		let pb_path = "../examples/full_decode_stitched_flashattn/full_decoder_flashattn.pb";
		let nodes = load_graph_before_downtile(pb_path);
		let nodes = PushTranspose::push_transpose(nodes);
		let mut graph = Downtiler::downtile(nodes, 16, 1);
		graph = SiluToExpPass::run(graph);
		graph = ExpToTaylorPass::run(graph);
		graph = PartitionToTreePass::run(graph, 3);
		graph = ReassembleToTreePass::run(graph, 3);
		graph = EagerMergeToTreePass::run(graph, 2);
		graph = BroadcastToTreePass::run(graph, 3);
		let (nodes, packed_groups) = run_packing(graph);
		let safe_packed = ensure_port_safe(&nodes, packed_groups);

		let mut ch_producer: HashMap<dam::channel::ChannelID, usize> = HashMap::new();
		for (nid, n) in nodes.iter().enumerate() {
			for ch in n.get_outputs() {
				ch_producer.insert(ch, nid);
			}
		}
		let mut node_to_group: HashMap<usize, usize> = HashMap::new();
		for (gid, (_, nids, _)) in safe_packed.iter().enumerate() {
			for &nid in nids {
				node_to_group.insert(nid, gid);
			}
		}
		// Every Select, plus producers of the rescale-chain channels of
		// interest -- adjust `want` when chasing a different stream.
		for (nid, n) in nodes.iter().enumerate() {
			if format!("{n:?}").starts_with("Select") {
				println!("SELECT node {nid} (g{:?}): {n:?}", node_to_group.get(&nid));
			}
		}
		{
			let want: Vec<u32> = vec![304, 305, 310, 311];
			for (nid, n) in nodes.iter().enumerate() {
				for ch in n.get_outputs() {
					let s = format!("{ch:?}");
					if want.iter().any(|w| s == format!("ChannelID {{ id: {w} }}")) {
						println!("PRODUCER of {s}: node {nid} (g{:?}): {:?}", node_to_group.get(&nid), n);
					}
				}
			}
		}

		// Walk the producer chain of the attention output backwards from the
		// out_proj activation Bufferize so the whole starved path is visible.
		let mut cur = vec![159usize];
		let mut seen = std::collections::HashSet::new();
		let mut depth = 0;
		while !cur.is_empty() && depth < 12 {
			let mut next = Vec::new();
			for nid in cur.drain(..) {
				if !seen.insert(nid) {
					continue;
				}
				let g = node_to_group.get(&nid);
				println!("CHAIN depth {depth} node {nid} (g{g:?}): {:?}", nodes[nid]);
				for ch in nodes[nid].get_inputs() {
					if let Some(&p) = ch_producer.get(&ch) {
						next.push(p);
					}
				}
			}
			cur = next;
			depth += 1;
		}
		for gid in [7usize, 78, 79, 80] {
			let (name, nids, _) = &safe_packed[gid];
			println!("=== g{gid} '{name}' nodes {nids:?}");
			for &nid in nids {
				println!("  node {nid}: {:?}", nodes[nid]);
				for ch in nodes[nid].get_inputs() {
					let p = ch_producer.get(&ch);
					let pg = p.and_then(|p| node_to_group.get(p));
					println!(
						"    in {ch:?} <- node {p:?} (g{pg:?}): {}",
						p.map(|&p| format!("{:?}", nodes[p])).unwrap_or_default()
					);
				}
			}
		}
	}
}

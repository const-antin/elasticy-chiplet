#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
//!
//! ## Per-port locking semantics
//!
//! Each selector iteration runs the equivalent of:
//!
//! ```text
//! let sel = selector.deq();
//! for port in sel.selected_ports() {
//!     while inputs[port].peek().st <= hold_rank {
//!         let out_st = min(in.st, hold_rank);
//!         output.enq(in with st = out_st);
//!         if in.st >= hold_rank { break; }
//!     }
//! }
//! ```
//!
//! Concretely:
//!
//! 1. **Dequeue the selector first.** The selector `Tile.data` may be
//!    multi-hot; every set bit `g` whose
//!    [`super::one_hot_routing::reassemble_port`] resolves inside this node
//!    becomes a selected port. Bits that resolve elsewhere are ignored.
//! 2. **For each selected port (in ascending bit order)**, lock onto that
//!    single input and drain it. Each dequeued flit is emitted with its `st`
//!    capped at `hold_rank` (`out_st = st.min(hold_rank)`). The drain stops
//!    after the boundary flit (`st >= hold_rank`) is emitted, or when the
//!    port produces an in-band [`Message::End`].
//! 3. **No clamp-to-`hold_rank-1`**, no held-by-one buffer: every per-port
//!    boundary stays at `st = hold_rank` in the output. A downstream
//!    Reassemble will see one boundary per drained port, in lock order.
//!
//! The selector is dequeued at the **start** of the iteration, so the upstream
//! broadcast is freed immediately and the lock state lives entirely inside the
//! `for` loop above.

use core::panic;
use std::println;

use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::hwsim_df::{
    data::{Message, Ref, TaggedTile},
    operators::{
        helpers::{advance_on_nothing, enqueue_now, wait_until},
        one_hot_routing::reassemble_port,
    },
};

/// Cap a data flit's `st` at `hold_rank` so per-port boundary tokens land at
/// exactly `st = hold_rank` regardless of how the upstream tagged them. Used
/// once per dequeued data flit on the lock-and-drain path. `Message::End` is
/// never produced through here.
fn cap_out_st(msg: Message, hold_rank: u8) -> Message {
    match msg {
        Message::Tile(t) => Message::Tile(TaggedTile {
            st: t.st.min(hold_rank),
            ..t
        }),
        Message::Ref(r) => Message::Ref(Ref {
            st: r.st.min(hold_rank),
            ..r
        }),
        Message::End => Message::End,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hwsim::hwsim_df::data::Tile;
    use dam::simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions};
    use dam::utility_contexts::{CheckerContext, GeneratorContext};

    fn tile(data: u128, st: u8) -> Message {
        Message::Tile(TaggedTile { tile: Tile { data }, st, t_st: 1 })
    }

    #[test]
    fn selector_below_hold_rank_preserves_zero_increment_boundary() {
        let mut pb = ProgramBuilder::default();
        let (data_tx, data_rx) = pb.bounded::<Message>(8);
        let (sel_tx, sel_rx) = pb.bounded::<Message>(8);
        let (out_tx, out_rx) = pb.bounded::<Message>(8);
        pb.add_child(GeneratorContext::new(
            || vec![tile(10, 0), tile(11, 2), tile(12, 1), tile(13, 2), Message::End].into_iter(),
            data_tx,
        ));
        pb.add_child(GeneratorContext::new(
            || vec![tile(1, 1), tile(1, 2), Message::End].into_iter(),
            sel_tx,
        ));
        pb.add_child(Reassemble::new(vec![data_rx], sel_rx, out_tx, vec![0], 0, 0, 2, 0));
        pb.add_child(CheckerContext::new(
            || vec![tile(10, 0), tile(11, 2), tile(12, 1), tile(13, 3), Message::End].into_iter(),
            out_rx,
        ));
        let executed = pb.initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
        executed.run_failures(|failures| assert!(failures.is_empty(), "{failures:?}"));
    }

    #[test]
    fn tree_branch_ignores_selectors_owned_by_other_branches() {
        let mut pb = ProgramBuilder::default();
        let (data_tx, data_rx) = pb.bounded::<Message>(8);
        let (sel_tx, sel_rx) = pb.bounded::<Message>(8);
        let (out_tx, out_rx) = pb.bounded::<Message>(8);
        pb.add_child(GeneratorContext::new(
            || vec![tile(10, 2), Message::End].into_iter(), data_tx));
        pb.add_child(GeneratorContext::new(
            || vec![tile(4, 1), tile(1, 1), tile(4, 2), Message::End].into_iter(), sel_tx));
        pb.add_child(Reassemble::new(vec![data_rx], sel_rx, out_tx, vec![0], 0, 0, 2, 0));
        pb.add_child(CheckerContext::new(
            || vec![tile(10, 2), Message::End].into_iter(), out_rx));
        let executed = pb.initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap().run(RunOptions::default());
        executed.run_failures(|failures| assert!(failures.is_empty(), "{failures:?}"));
    }

    #[test]
    fn multihot_selector_closes_group_only_after_last_expert() {
        let mut pb = ProgramBuilder::default();
        let (a_tx, a_rx) = pb.bounded::<Message>(8);
        let (b_tx, b_rx) = pb.bounded::<Message>(8);
        let (sel_tx, sel_rx) = pb.bounded::<Message>(8);
        let (out_tx, out_rx) = pb.bounded::<Message>(8);
        pb.add_child(GeneratorContext::new(
            || vec![tile(10, 3), Message::End].into_iter(), a_tx));
        pb.add_child(GeneratorContext::new(
            || vec![tile(20, 3), Message::End].into_iter(), b_tx));
        pb.add_child(GeneratorContext::new(
            || vec![tile(3, 3), Message::End].into_iter(), sel_tx));
        pb.add_child(Reassemble::new(vec![a_rx, b_rx], sel_rx, out_tx,
                                     vec![0, 1], 0, 1, 2, 0));
        pb.add_child(CheckerContext::new(
            || vec![tile(10, 2), tile(20, 4), Message::End].into_iter(), out_rx));
        let executed = pb.initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap().run(RunOptions::default());
        executed.run_failures(|failures| assert!(failures.is_empty(), "{failures:?}"));
    }

    #[test]
    fn multihot_tree_preserves_experts_and_one_group_boundary() {
        let mut pb = ProgramBuilder::default();
        let (a_tx, a_rx) = pb.bounded::<Message>(8);
        let (b_tx, b_rx) = pb.bounded::<Message>(8);
        let (c_tx, c_rx) = pb.bounded::<Message>(8);
        for (tx, value) in [(a_tx, 10), (b_tx, 20), (c_tx, 30)] {
            pb.add_child(GeneratorContext::new(
                move || vec![tile(value, 3), Message::End].into_iter(), tx));
        }
        let (sel_a_tx, sel_a_rx) = pb.bounded::<Message>(8);
        let (sel_b_tx, sel_b_rx) = pb.bounded::<Message>(8);
        let (sel_root_tx, sel_root_rx) = pb.bounded::<Message>(8);
        for tx in [sel_a_tx, sel_b_tx, sel_root_tx] {
            pb.add_child(GeneratorContext::new(
                || vec![tile(7, 3), Message::End].into_iter(), tx));
        }
        let (left_tx, left_rx) = pb.bounded::<Message>(8);
        let (right_tx, right_rx) = pb.bounded::<Message>(8);
        let (out_tx, out_rx) = pb.bounded::<Message>(8);
        pb.add_child(Reassemble::new(vec![a_rx, b_rx], sel_a_rx, left_tx,
                                     vec![0, 1], 0, 1, 2, 0));
        pb.add_child(Reassemble::new(vec![c_rx], sel_b_rx, right_tx,
                                     vec![2], 2, 2, 2, 1));
        // Bits 0 and 1 both select the left subtree and must both be drained.
        pb.add_child(Reassemble::new(vec![left_rx, right_rx], sel_root_rx, out_tx,
                                     vec![0, 2], 0, 2, 2, 2));
        pb.add_child(CheckerContext::new(
            || vec![tile(10, 2), tile(20, 2), tile(30, 4), Message::End].into_iter(), out_rx));
        let executed = pb.initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap().run(RunOptions::default());
        executed.run_failures(|failures| assert!(failures.is_empty(), "{failures:?}"));
    }

    #[test]
    fn nested_reassembly_does_not_accumulate_stop_rank_bias() {
        let mut pb = ProgramBuilder::default();
        let (data_tx, data_rx) = pb.bounded::<Message>(8);
        let (sel_tx, sel_rx) = pb.bounded::<Message>(8);
        let (out_tx, out_rx) = pb.bounded::<Message>(8);
        pb.add_child(GeneratorContext::new(
            || vec![tile(10, 3), Message::End].into_iter(), data_tx));
        pb.add_child(GeneratorContext::new(
            || vec![tile(1, 2), Message::End].into_iter(), sel_tx));
        pb.add_child(Reassemble::new(vec![data_rx], sel_rx, out_tx, vec![0], 0, 0, 2, 0));
        pb.add_child(CheckerContext::new(
            || vec![tile(10, 3), Message::End].into_iter(), out_rx));
        let executed = pb.initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap().run(RunOptions::default());
        executed.run_failures(|failures| assert!(failures.is_empty(), "{failures:?}"));
    }
}

#[context_macro]
pub struct Reassemble {
    inputs: Vec<Receiver<Message>>,
    sel: Receiver<Message>,
    output: Sender<Message>,
    partition_indices: Vec<usize>,
    idx_lo: usize,
    /// Inclusive upper bound of the selector-bit range owned by this
    /// Reassemble. Combined with `idx_lo` and `partition_indices` this
    /// gives each input port a contiguous half-open `[lo, hi)` range of
    /// global selector bits — see [`reassemble_port`]. Required so that
    /// at hierarchical inner levels (where `partition_indices` is sparse
    /// because `stride > 1`) interior bits resolve correctly via range
    /// match instead of exact match.
    idx_hi: usize,
    /// Drain selected port until `st >= hold_rank`, then consume next selector.
    hold_rank: u8,
    /// IR graph node id, used purely as a label in instrumentation prints.
    id: usize,
}

/// Dense layout (`partition_indices.len() == n_inputs`) requires
/// `partition_indices[0] == idx_lo` (port 0's range starts at `idx_lo`) —
/// see [`reassemble_port`]'s contract. Some producers (e.g. the perf-IR
/// parser's `FlatReassemble` handling) build this as a 1-indexed `1..=n`
/// range instead of `0..n`; detect that specific convention and normalize
/// it back to 0-indexed so routing below is unaffected. Sparse/hierarchical
/// layouts (`partition_indices.len() + 1 == n_inputs`) are untouched, since
/// their `partition_indices[0]` already means port 1's start, not port 0's.
fn normalize_dense_partition_indices(
    mut partition_indices: Vec<usize>,
    n_inputs: usize,
    idx_lo: usize,
) -> Vec<usize> {
    if partition_indices.len() == n_inputs && partition_indices.first() == Some(&(idx_lo + 1)) {
        for v in &mut partition_indices {
            *v -= 1;
        }
    }
    partition_indices
}

impl Reassemble {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        inputs: Vec<Receiver<Message>>,
        sel: Receiver<Message>,
        output: Sender<Message>,
        partition_indices: Vec<usize>,
        idx_lo: usize,
        idx_hi: usize,
        hold_rank: u8,
        id: usize,
    ) -> Self {
        let partition_indices =
            normalize_dense_partition_indices(partition_indices, inputs.len(), idx_lo);
        let s = Self {
            inputs,
            sel,
            output,
            partition_indices,
            idx_lo,
            idx_hi,
            hold_rank,
            id,
            context_info: ContextInfo::default(),
        };
        for i in &s.inputs {
            i.attach_receiver(&s);
        }
        s.sel.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }

    /// Reverse of [`super::one_hot_routing::reassemble_port`]: local port → global
    /// selector bit, derived from the metadata baked into this Reassemble.
    fn global_index_for_port(&self, port: usize) -> Option<usize> {
        let n = self.inputs.len();
        if self.partition_indices.len() == n {
            self.partition_indices.get(port).copied()
        } else if port == 0 {
            Some(self.idx_lo)
        } else {
            self.partition_indices.get(port).copied()
        }
    }
}

impl Context for Reassemble {
    fn init(&mut self) {}

    fn run(&mut self) {
        if self.inputs.is_empty() {
            return;
        }
        let n_inputs = self.inputs.len();
        let mut ended: Vec<bool> = vec![false; n_inputs];
        let mut sel_ended = false;
        // Per-input counter of completed full logical tiles (each time the leaf
        // drains a selected input from a token whose `st >= hold_rank`).
        let mut tiles_per_port: Vec<usize> = vec![0; n_inputs];
        let mut sel_iterations: usize = 0;
        println!(
            "[Reassemble n{}] start: inputs={} idx_lo={} idx_hi={} partition_indices={:?} hold_rank={}",
            self.id,
            n_inputs,
            self.idx_lo,
            self.idx_hi,
            self.partition_indices,
            self.hold_rank
        );

        // Helper: check whether all data inputs have finished. Once true and
        // the selector channel is also ended, emit End and exit the run loop.
        loop {
            // First absorb any End that may already be sitting on a data input,
            // so a closed-after-End check happens deterministically.
            for k in 0..self.inputs.len() {
                if ended[k] {
                    continue;
                }
                if let PeekResult::Something(el) = self.inputs[k].peek() {
                    if matches!(el.data, Message::End) {
                        wait_until(&self.time, el.time);
                        self.inputs[k].dequeue(&self.time).unwrap();
                        ended[k] = true;
                        let g = self
                            .global_index_for_port(k)
                            .map(|g| g.to_string())
                            .unwrap_or_else(|| "?".to_string());
                        println!(
                            "[Reassemble n{}] input[{}] (global={}) END after {} full tiles",
                            self.id, k, g, tiles_per_port[k]
                        );
                        self.time.incr_cycles(1);
                    }
                }
            }
            if ended.iter().all(|&b| b) && sel_ended {
                println!(
                    "[Reassemble n{}] DONE after {} selector iterations; tiles_per_input={:?}",
                    self.id, sel_iterations, tiles_per_port
                );
                enqueue_now(&self.time, &self.output, Message::End);
                self.time.incr_cycles(1);
                return;
            }

            match self.sel.peek() {
                PeekResult::Closed => {
                    if sel_ended {
                        // Selector channel was drained earlier (we dequeued `End`).
                        // The remaining work is to wait for the data inputs' Ends
                        // and then emit our own trailing End above.
                        self.time.incr_cycles(1);
                        continue;
                    }
                    panic!("Reassemble: sel channel closed without Message::End");
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Something(el_sel) => {
                    if matches!(el_sel.data, Message::End) {
                        wait_until(&self.time, el_sel.time);
                        self.sel.dequeue(&self.time).unwrap();
                        sel_ended = true;
                        self.time.incr_cycles(1);
                        continue;
                    }
                    let sel_mask: u128 = match &el_sel.data {
                        Message::Tile(t) => t.tile.data,
                        _ => 0,
                    };
                    println!("Reassemble: Input {:?}", el_sel.data);
                    let st_add;
                    let ports = match &el_sel.data {
                        Message::Tile(t) => {
                            let bits = t.tile.data;
                            if bits == 0 {
                                panic!("Reassemble: selector Tile.data must have at least one bit set");
                            }
                            let mut ps = Vec::new();
                            let mut remaining = bits;
                            while remaining != 0 {
                                let g = remaining.trailing_zeros() as usize;
                                remaining &= remaining - 1;
                                if let Some(p) = reassemble_port(
                                    g,
                                    self.inputs.len(),
                                    &self.partition_indices,
                                    self.idx_lo,
                                    self.idx_hi,
                                ) {
                                    ps.push(p);
                                }
                            }
                            // Add before subtracting: st = hold_rank - 1 is a
                            // valid zero increment (e.g. selector st 1 after
                            // downtiling raises the data hold rank to 2).
                            // Widen so the intermediate st + 1 also fits.
                            st_add = u8::try_from(
                                (u16::from(t.st) + 1)
                                    .checked_sub(u16::from(self.hold_rank))
                                    .expect("Reassemble: selector stop plus one is below hold rank"),
                            )
                            .expect("Reassemble: stop increment exceeds u8");
                            ps
                        }
                        Message::Ref(_) => {
                            panic!("Reassemble: selector must be Tile with one-hot data, got Ref")
                        }
                        Message::End => unreachable!(),
                    };
                    println!("Reassemble: The st is {:?}", st_add);
                    let sel_time = el_sel.time;

                    // Dequeue the selector up front (pseudocode step 1:
                    // `let sel = selector.deq()`). The lock state lives
                    // entirely inside the `for` loop below.
                    wait_until(&self.time, sel_time);
                    self.sel.dequeue(&self.time).unwrap();
                    sel_iterations += 1;

                    if ports.is_empty() {
                        // No bits map to local ports — selector consumed,
                        // move on to the next iteration.
                        continue;
                    }

                    // Per-port lock-and-drain.
                    //
                    //   for port in ports {
                    //     while peek(port).st <= hold_rank {
                    //       enqueue with st = min(in.st, hold_rank);
                    //       if in.st >= hold_rank { break; }
                    //     }
                    //   }
                    //
                    // While locked we never peek any other input — we just
                    // wait if the locked port has nothing. Each per-port
                    // boundary keeps `st = hold_rank` in the output (no
                    // clamp-to-`hold_rank - 1`, no held-by-one buffer).
                    for (selected_idx, &port) in ports.iter().enumerate() {
                        if ended[port] {
                            panic!(
                                "Reassemble n{}: selector mask 0x{:x} selects port {} (global {:?}) but that input has already ended",
                                self.id,
                                sel_mask,
                                port,
                                self.global_index_for_port(port)
                            );
                        }
                        let mut port_done = false;
                        while !port_done {
                            match self.inputs[port].peek() {
                                PeekResult::Closed => {
                                    panic!(
                                        "Reassemble n{}: data input {} closed without Message::End",
                                        self.id, port
                                    );
                                }
                                PeekResult::Nothing(t2) => {
                                    advance_on_nothing(&self.time, t2);
                                }
                                PeekResult::Something(el_d) => {
                                    wait_until(&self.time, el_d.time);
                                    let mut m = self.inputs[port]
                                        .dequeue(&self.time)
                                        .unwrap()
                                        .data;
                                    if matches!(m, Message::End) {
                                        ended[port] = true;
                                        let g = self
                                            .global_index_for_port(port)
                                            .map(|g| g.to_string())
                                            .unwrap_or_else(|| "?".to_string());
                                        println!(
                                            "[Reassemble n{}] input[{}] (global={}) END mid-drain after {} full tiles",
                                            self.id, port, g, tiles_per_port[port]
                                        );
                                        // Locked port ended without a
                                        // boundary — release the lock and
                                        // continue with the next selected
                                        // port.
                                        port_done = true;
                                        continue;
                                    }
                                    let done = match m {
                                        Message::Tile(t) => { t.st },
                                        Message::Ref(r) => r.st,
                                        Message::End => unreachable!(),
                                    }>= self.hold_rank;
                                    println!("M without st_add: {:?}", m);
                                    println!("My st_add is {} and hold_rank is {}", st_add, self.hold_rank);
                                    if done {
                                        // A child reassembly may already have
                                        // added this selector's boundary rank.
                                        // Normalize before applying our own
                                        // selector, rather than adding at every
                                        // level of the wide reassembly tree.
                                        m = cap_out_st(m, self.hold_rank);
                                        // Only the final expert closes this selector's
                                        // group. Earlier boundaries remain at hold_rank
                                        // so the downstream expert sum does not drain.
                                        let group_stop = if selected_idx + 1 == ports.len() {
                                            st_add
                                        } else { 0 };
                                        match &mut m {
                                            Message::Tile(t) => {
                                                t.st += group_stop;
                                            },
                                            Message::Ref(r) => {
                                                r.st += group_stop;
                                            },
                                            Message::End => unreachable!(),
                                        };
                                        println!("M with st_add: {:?}", m);
                                    }
                                    enqueue_now(&self.time, &self.output, m);
                                    self.time.incr_cycles(1);
                                    if done {
                                        tiles_per_port[port] += 1;
                                        let g = self
                                            .global_index_for_port(port)
                                            .map(|g| g.to_string())
                                            .unwrap_or_else(|| "?".to_string());
                                        println!(
                                            "[Reassemble n{}] full tile complete: input[{}] (global={}) count={} sel_iter={} sel_mask=0x{:x}",
                                            self.id, port, g, tiles_per_port[port], sel_iterations, sel_mask
                                        );
                                        port_done = true;
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

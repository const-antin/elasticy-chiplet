#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
//! Selector `Tile.data` must be **one-hot** (exactly one bit set); see [`super::one_hot_routing`].
//! When `hold_rank > 0`, the selector is only dequeued when an input token’s stop rank is `>= hold_rank`
//! (symmetric to [`super::Partition`] / BSV `sel_accept_wire`).
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::hwsim_df::{
    data::Message,
    operators::{
        helpers::{advance_on_nothing, enqueue_now, message_stop_rank, wait_until},
        one_hot_routing::{global_one_hot_index, reassemble_port},
    },
};

#[context_macro]
pub struct Reassemble {
    inputs: Vec<Receiver<Message>>,
    sel: Receiver<Message>,
    output: Sender<Message>,
    partition_indices: Vec<usize>,
    idx_lo: usize,
    /// Drain selected port until `st >= hold_rank`, then consume next selector.
    hold_rank: u8,
}

impl Reassemble {
    pub fn new(
        inputs: Vec<Receiver<Message>>,
        sel: Receiver<Message>,
        output: Sender<Message>,
        partition_indices: Vec<usize>,
        idx_lo: usize,
        hold_rank: u8,
    ) -> Self {
        let s = Self {
            inputs,
            sel,
            output,
            partition_indices,
            idx_lo,
            hold_rank,
            context_info: ContextInfo::default(),
        };
        for i in &s.inputs {
            i.attach_receiver(&s);
        }
        s.sel.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for Reassemble {
    fn init(&mut self) {}

    fn run(&mut self) {
        if self.inputs.is_empty() {
            return;
        }
        let mut ended: Vec<bool> = vec![false; self.inputs.len()];
        let mut sel_ended = false;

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
                        self.time.incr_cycles(1);
                    }
                }
            }
            if ended.iter().all(|&b| b) && sel_ended {
                enqueue_now(&self.time, &self.output, Message::End);
                self.time.incr_cycles(1);
                return;
            }

            match self.sel.peek() {
                PeekResult::Closed => {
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
                                ) {
                                    ps.push(p);
                                }
                            }
                            ps
                        }
                        Message::Ref(_) => {
                            panic!("Reassemble: selector must be Tile with one-hot data, got Ref")
                        }
                        Message::End => unreachable!(),
                    };
                    if ports.is_empty() {
                        wait_until(&self.time, el_sel.time);
                        self.sel.dequeue(&self.time).unwrap();
                        self.time.incr_cycles(1);
                        continue;
                    }
                    // Wait for at least one port to be ready before consuming selector.
                    match self.inputs[ports[0]].peek() {
                        PeekResult::Closed => {
                            panic!("Reassemble: data input {} closed without Message::End", ports[0]);
                        }
                        PeekResult::Nothing(t2) => advance_on_nothing(&self.time, t2),
                        PeekResult::Something(el_first) => {
                            wait_until(&self.time, el_sel.time.max(el_first.time));
                            let mut pending = ports;
                            let mut sel_dequeued = false;
                            while !pending.is_empty() {
                                let mut advanced = false;
                                let mut i = 0;
                                while i < pending.len() {
                                    let port = pending[i];
                                    match self.inputs[port].peek() {
                                        PeekResult::Closed => {
                                            panic!("Reassemble: data input {} closed without Message::End", port);
                                        }
                                        PeekResult::Something(el_d) => {
                                            wait_until(&self.time, el_d.time);
                                            if !sel_dequeued {
                                                let at_boundary = self.hold_rank == 0
                                                    || message_stop_rank(&el_d.data)
                                                        >= self.hold_rank;
                                                if at_boundary {
                                                    self.sel.dequeue(&self.time).unwrap();
                                                    sel_dequeued = true;
                                                }
                                            }
                                            let m = self.inputs[port]
                                                .dequeue(&self.time)
                                                .unwrap()
                                                .data;
                                            let done = match &m {
                                                Message::Tile(t) => t.st >= self.hold_rank,
                                                Message::Ref(r) => r.st >= self.hold_rank,
                                                Message::End => true,
                                            };
                                            if matches!(m, Message::End) {
                                                ended[port] = true;
                                                pending.swap_remove(i);
                                            } else {
                                                enqueue_now(&self.time, &self.output, m);
                                                self.time.incr_cycles(1);
                                                if done {
                                                    pending.swap_remove(i);
                                                } else {
                                                    i += 1;
                                                }
                                            }
                                            advanced = true;
                                        }
                                        PeekResult::Nothing(_) => {
                                            i += 1;
                                        }
                                    }
                                }
                                if !advanced {
                                    let min_t = pending
                                        .iter()
                                        .filter_map(|&p| match self.inputs[p].peek() {
                                            PeekResult::Nothing(t) => Some(t),
                                            _ => None,
                                        })
                                        .min();
                                    if let Some(t) = min_t {
                                        advance_on_nothing(&self.time, t);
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

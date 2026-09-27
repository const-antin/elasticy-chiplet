#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::hwsim_df::{
    data::{Message, Ref, TaggedTile, Tile},
    operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
};

use crate::hwsim::hwsim_df::operators::types::BinaryTileFn;

// --- Accum ---------------------------------------------------------------

#[context_macro]
pub struct Accum {
    rank: u8,
    f: BinaryTileFn,
    input: Receiver<Message>,
    output: Sender<Message>,
    acc: Option<Tile>,
}

impl Accum {
    pub fn new(
        rank: u8,
        f: BinaryTileFn,
        input: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            rank,
            f,
            input,
            output,
            acc: None,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for Accum {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let data = self.input.dequeue(&self.time).unwrap().data;
                    if matches!(data, Message::End) {
                        // Match the hardware arithmetic accumulator: End closes
                        // a partial reduction, then follows its result. Enqueue
                        // may block, preserving this order under backpressure.
                        if let Some(tile) = self.acc.take() {
                            enqueue_now(&self.time, &self.output, Message::Tile(TaggedTile {
                                tile,
                                st: self.rank,
                                t_st: 0,
                            }));
                            self.time.incr_cycles(1);
                        }
                        enqueue_now(&self.time, &self.output, Message::End);
                        self.time.incr_cycles(1);
                        return;
                    }
                    if let Message::Tile(tin) = data {
                        let new_acc_tile = match self.acc {
                            Some(prev) => (self.f)(prev, tin.tile),
                            None => tin.tile,
                        };
                        if tin.st >= self.rank {
                            // Drain: emit the accumulated tile with the
                            // trigger's `t_st` passed through. The IR
                            // `nodes::Accum` represents a logical reduction,
                            // but the drain trigger's `t_st` may already
                            // correspond to either the reduced level or an
                            // inner level (depending on how upstream operators
                            // have shaped the logical hierarchy). We therefore
                            // do NOT unconditionally decrement here —
                            // decrementing inner boundaries (t_st < reduced
                            // level) would erase inner-dim structure for
                            // downstream consumers. The K_log accum case
                            // where decrement IS required is handled by
                            // `BufferNode::accum_ingest` via the
                            // `accum_reduces_t_st_level` flag — see
                            // `T_ST.md` §5. Standalone `Accum` is the
                            // pre-downtile path and keeps the passthrough
                            // semantics consumers expect.
                            let out_st = tin.st - self.rank;
                            let msg = Message::Tile(TaggedTile {
                                tile: new_acc_tile,
                                st: out_st,
                                t_st: tin.t_st,
                            });
                            enqueue_now(&self.time, &self.output, msg);
                            self.acc = None;
                        } else {
                            self.acc = Some(new_acc_tile);
                        }
                    }
                    self.time.incr_cycles(1);
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => {
                    panic!("Accum: input channel closed without Message::End");
                }
            }
        }
    }
}

// --- AccumRetile (column gather — stub merge on empty Tile) --------------

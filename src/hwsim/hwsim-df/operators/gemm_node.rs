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

// --- GemmNode (passthrough-style) / EagerMerge (round-robin) --------------

#[context_macro]
pub struct GemmNode {
    product: BinaryTileFn,
    accumulate: BinaryTileFn,
    in_a: Receiver<Message>,
    in_b: Receiver<Message>,
    in_c: Receiver<Message>,
    out_a: Sender<Message>,
    out_b: Sender<Message>,
    out_c: Sender<Message>,
    weight: Option<Tile>,
    loads_left: u8,
}

impl GemmNode {
    pub fn new(
        product: BinaryTileFn,
        accumulate: BinaryTileFn,
        num_weight_loads: u8,
        in_a: Receiver<Message>,
        in_b: Receiver<Message>,
        in_c: Receiver<Message>,
        out_a: Sender<Message>,
        out_b: Sender<Message>,
        out_c: Sender<Message>,
    ) -> Self {
        let s = Self {
            product,
            accumulate,
            in_a,
            in_b,
            in_c,
            out_a,
            out_b,
            out_c,
            weight: None,
            loads_left: num_weight_loads,
            context_info: ContextInfo::default(),
        };
        s.in_a.attach_receiver(&s);
        s.in_b.attach_receiver(&s);
        s.in_c.attach_receiver(&s);
        s.out_a.attach_sender(&s);
        s.out_b.attach_sender(&s);
        s.out_c.attach_sender(&s);
        s
    }
}

impl Context for GemmNode {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            if self.loads_left > 0 {
                match self.in_b.peek() {
                    PeekResult::Something(el) => {
                        wait_until(&self.time, el.time);
                        let m = self.in_b.dequeue(&self.time).unwrap().data;
                        if let Message::Tile(t) = m {
                            self.loads_left = self.loads_left.saturating_sub(1);
                            if self.loads_left == 0 {
                                self.weight = Some(t.tile);
                            }
                        }
                        enqueue_now(&self.time, &self.out_b, m);
                    }
                    PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                    PeekResult::Closed => return,
                }
                self.time.incr_cycles(1);
                continue;
            }
            if self.weight.is_none() {
                return;
            }
            match (self.in_a.peek(), self.in_c.peek()) {
                (PeekResult::Closed, _) | (_, PeekResult::Closed) => return,
                (PeekResult::Something(ea), _) => {
                    wait_until(&self.time, ea.time);
                    let ma = self.in_a.dequeue(&self.time).unwrap().data;
                    let w = self.weight.unwrap();
                    if let Message::Tile(ta) = ma {
                        let pres = (self.product)(ta.tile, w);
                        if let PeekResult::Something(ec) = self.in_c.peek() {
                            wait_until(&self.time, ec.time);
                            let mc = self.in_c.dequeue(&self.time).unwrap().data;
                            if let Message::Tile(tc) = mc {
                                let out = (self.accumulate)(pres, tc.tile);
                                enqueue_now(
                                    &self.time,
                                    &self.out_c,
                                    Message::Tile(TaggedTile {
                                        tile: out,
                                        st: tc.st,
                                        end: tc.end,
                                    }),
                                );
                            }
                        } else {
                            enqueue_now(
                                &self.time,
                                &self.out_c,
                                Message::Tile(TaggedTile {
                                    tile: pres,
                                    st: ta.st,
                                    end: ta.end,
                                }),
                            );
                        }
                    }
                    self.time.incr_cycles(1);
                }
                (PeekResult::Nothing(t), _) => advance_on_nothing(&self.time, t),
            }
        }
    }
}

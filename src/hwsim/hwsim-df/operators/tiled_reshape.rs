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

// --- TiledReshape / TiledRetileStreamify (simplified) ---------------------

#[context_macro]
pub struct TiledReshape {
    chunk_size: u8,
    input: Receiver<Message>,
    output: Sender<Message>,
    count_rank: u8,
}

impl TiledReshape {
    pub fn new(chunk_size: u8, input: Receiver<Message>, output: Sender<Message>) -> Self {
        let s = Self {
            chunk_size,
            input,
            output,
            count_rank: 0,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for TiledReshape {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.input.dequeue(&self.time).unwrap().data;
                    if let Message::Tile(mut t) = m {
                        if t.st > 2 || t.end {
                            // BSV: st > 2 || et > 0 — fire through with st+1, reset.
                            t.st = t.st.saturating_add(1);
                            self.count_rank = 0;
                        } else if t.st == 2 {
                            // BSV: st == 2 && et == 0 — count chunks.
                            self.count_rank = self.count_rank.saturating_add(1);
                            if self.count_rank == self.chunk_size {
                                t.st = t.st.saturating_add(1);
                                self.count_rank = 0;
                            }
                        }
                        // st == 0 || st == 1: pass through unchanged.
                        enqueue_now(&self.time, &self.output, Message::Tile(t));
                    } else {
                        enqueue_now(&self.time, &self.output, m);
                    }
                    self.time.incr_cycles(1);
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => return,
            }
        }
    }
}

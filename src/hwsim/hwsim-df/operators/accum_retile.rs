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

#[context_macro]
pub struct AccumRetile {
    rank: u8,
    col_limit: u8,
    input: Receiver<Message>,
    output: Sender<Message>,
    col: u8,
    acc_tile: Tile,
}

impl AccumRetile {
    pub fn new(
        rank: u8,
        col_limit: u8,
        input: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            rank,
            col_limit,
            input,
            output,
            col: 0,
            acc_tile: Tile::default(),
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for AccumRetile {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let data = self.input.dequeue(&self.time).unwrap().data;
                    if let Message::Tile(tin) = data {
                        self.acc_tile = tin.tile;
                        let is_last = self.col + 1 >= self.col_limit || tin.st >= self.rank;
                        if is_last {
                            let out_st = tin.st.saturating_sub(self.rank);
                            enqueue_now(
                                &self.time,
                                &self.output,
                                Message::Tile(TaggedTile {
                                    tile: self.acc_tile,
                                    st: out_st,
                                    end: tin.end,
                                }),
                            );
                            self.col = 0;
                        } else {
                            self.col = self.col.saturating_add(1);
                        }
                    }
                    self.time.incr_cycles(1);
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => return,
            }
        }
    }
}

// --- AccumBigTile (simplified FSM) ----------------------------------------


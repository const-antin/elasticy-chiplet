#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::compiler::df::{
    data::{Message, Ref, TaggedTile, Tile},
    operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
};

#[context_macro]
pub struct AccumRetile {
    bf16_rows: bool,
    rank: u8,
    col_limit: u8,
    input: Receiver<Message>,
    output: Sender<Message>,
    col: u8,
    acc_tile: Tile,
}

impl AccumRetile {
    pub fn with_bf16_rows(mut self, enabled: bool) -> Self { self.bf16_rows=enabled; self }
    pub fn new(
        rank: u8,
        col_limit: u8,
        input: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            bf16_rows: false,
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
        let shift = 128u32 / self.col_limit as u32;
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let data = self.input.dequeue(&self.time).unwrap().data;
                    if matches!(data, Message::End) {
                        debug_assert!(
                            self.col == 0 && self.acc_tile == Tile::default(),
                            "AccumRetile: End arrived mid-accumulation (col={}, acc=0x{:032x})",
                            self.col,
                            self.acc_tile.data
                        );
                        enqueue_now(&self.time, &self.output, Message::End);
                        self.time.incr_cycles(1);
                        return;
                    }
                    if let Message::Tile(tin) = data {
                        let mut packed = self.acc_tile;
                        if self.bf16_rows {
                            assert!(self.col < 16);
                            packed.set_word(2*self.col as usize, tin.tile.data);
                            packed.set_word(2*self.col as usize+1, tin.tile.upper);
                        } else {
                            packed.data |= tin.tile.data << (shift * self.col as u32);
                        }

                        let is_last =
                            self.col + 1 >= self.col_limit || tin.st >= self.rank;

                        if is_last {
                            let out_st = tin.st.saturating_sub(self.rank);
                            enqueue_now(
                                &self.time,
                                &self.output,
                                Message::Tile(TaggedTile {
                                    tile: packed,
                                    st: out_st,
                                    t_st: tin.t_st,
                                }),
                            );
                            self.col = 0;
                            self.acc_tile = Tile::default();
                        } else {
                            self.col += 1;
                            self.acc_tile = packed;
                        }
                    }
                    self.time.incr_cycles(1);
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => {
                    panic!("AccumRetile: input channel closed without Message::End");
                }
            }
        }
    }
}

// --- AccumLogicalTile (simplified FSM) ----------------------------------------


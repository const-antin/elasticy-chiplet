#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
//!
//! [`TiledReshape`] follows the `mkTiledReshape` BSV rules: stop-token handling on rank-3
//! tiles, chunk-size gating at `st == 2`, and **internal** pad emission when `st > 2` or `end`
//! using `num_cols` × `num_rows` × `chunk_size` coordinates (`pad_tile` payload).
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::hwsim_df::{
    data::{Message, TaggedTile, Tile},
    operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
};

#[derive(Clone, Copy)]
struct HeldTile {
    data: Tile,
    orig_st: u8,
}

#[context_macro]
pub struct TiledReshape {
    chunk_size: u8,
    num_cols: u8,
    num_rows: u8,
    pad_tile: Tile,
    input: Receiver<Message>,
    output: Sender<Message>,
    held: Option<HeldTile>,
    col_rank: u8,
    row_rank: u8,
    count_rank: u8,
    started_padding: bool,
}

impl TiledReshape {
    pub fn new(
        chunk_size: u8,
        num_cols: u8,
        num_rows: u8,
        pad_tile: Tile,
        input: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        assert!(chunk_size > 0, "TiledReshape: chunk_size must be > 0");
        assert!(num_cols > 0, "TiledReshape: num_cols must be > 0");
        assert!(num_rows > 0, "TiledReshape: num_rows must be > 0");
        let s = Self {
            chunk_size,
            num_cols,
            num_rows,
            pad_tile,
            input,
            output,
            held: None,
            col_rank: 0,
            row_rank: 0,
            count_rank: 0,
            started_padding: false,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }

    /// One output cycle for the currently held input. Returns `(message, consume_input)` where
    /// `consume_input` mirrors BSV `next_dequeue_input`: clear [`Self::held`] when true.
    fn step_held(&mut self, h: &HeldTile) -> (TaggedTile, bool) {
        let st = h.orig_st;

        // BSV: st == 0 || st == 1 — always before chunk / padding.
        if st == 0 || st == 1 {
            let out = TaggedTile {
                tile: h.data,
                st,
                t_st: 0,
            };
            let next_col = if self.col_rank + 1 == self.num_cols {
                0
            } else {
                self.col_rank + 1
            };
            let next_row = if st == 1 {
                self.row_rank.saturating_add(1)
            } else {
                self.row_rank
            };
            self.col_rank = next_col;
            self.row_rank = next_row;
            return (out, true);
        }

        // BSV: st == 2 — chunk counter; reset row/col each such message.
        if st == 2 {
            self.row_rank = 0;
            self.col_rank = 0;
            let (out_st, next_count) = if self.count_rank + 1 == self.chunk_size {
                (st.saturating_add(1), 0)
            } else {
                (st, self.count_rank.saturating_add(1))
            };
            self.count_rank = next_count;
            return (
                TaggedTile {
                    tile: h.data,
                    st: out_st,
                    t_st: 0,
                },
                true,
            );
        }

        // BSV: st > 2 — padding / partial-tile walk.
        if !self.started_padding {
            let corner_a = self.col_rank == 0 && self.row_rank == 0 && self.count_rank == 0;
            let corner_b = self.col_rank + 1 == self.num_cols
                && self.row_rank + 1 == self.num_rows
                && self.count_rank + 1 == self.chunk_size;
            if corner_a || corner_b {
                let out = TaggedTile {
                    tile: h.data,
                    st: st.saturating_add(1),
                    t_st: 0,
                };
                self.col_rank = 0;
                self.row_rank = 0;
                self.count_rank = 0;
                return (out, true);
            }
            self.started_padding = true;
            let out = TaggedTile {
                tile: h.data,
                st: 2,
                t_st: 0,
            };
            if self.col_rank + 1 < self.num_cols {
                self.col_rank += 1;
            } else if self.col_rank + 1 == self.num_cols && self.row_rank + 1 < self.num_rows {
                self.col_rank = 0;
                self.row_rank += 1;
            } else if self.col_rank + 1 == self.num_cols && self.row_rank + 1 == self.num_rows {
                self.col_rank = 0;
                self.row_rank = 0;
                self.count_rank = self.count_rank.saturating_add(1);
            } else {
                panic!(
                    "TiledReshape: invalid grid ({}, {}, {}) for {}x{}",
                    self.col_rank, self.row_rank, self.count_rank, self.num_cols, self.num_rows
                );
            }
            return (out, false);
        }

        // started_padding — emit synthetic pad tiles (BSV: Tag_Tile from pad_value).
        let pad = self.pad_tile;
        if self.col_rank + 1 == self.num_cols
            && self.row_rank + 1 == self.num_rows
            && self.count_rank + 1 == self.chunk_size
        {
            self.started_padding = false;
            self.col_rank = 0;
            self.row_rank = 0;
            self.count_rank = 0;
            let out = TaggedTile {
                tile: pad,
                st: st.saturating_add(1),
                t_st: 0,
            };
            return (out, true);
        }
        if self.col_rank + 1 < self.num_cols {
            self.col_rank += 1;
            return (
                TaggedTile {
                    tile: pad,
                    st: 0,
                    t_st: 0,
                },
                false,
            );
        }
        if self.col_rank + 1 == self.num_cols && self.row_rank + 1 < self.num_rows {
            self.col_rank = 0;
            self.row_rank += 1;
            return (
                TaggedTile {
                    tile: pad,
                    st: 1,
                    t_st: 0,
                },
                false,
            );
        }
        if self.col_rank + 1 == self.num_cols && self.row_rank + 1 == self.num_rows {
            self.col_rank = 0;
            self.row_rank = 0;
            self.count_rank = self.count_rank.saturating_add(1);
            return (
                TaggedTile {
                    tile: pad,
                    st: 2,
                    t_st: 0,
                },
                false,
            );
        }
        panic!(
            "TiledReshape: invalid pad step ({}, {}, {}) for {}x{}x{}",
            self.col_rank,
            self.row_rank,
            self.count_rank,
            self.num_cols,
            self.num_rows,
            self.chunk_size
        );
    }
}

impl Context for TiledReshape {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            if self.held.is_none() {
                match self.input.peek() {
                    PeekResult::Something(el) => {
                        wait_until(&self.time, el.time);
                        let m = self.input.dequeue(&self.time).unwrap().data;
                        match m {
                            Message::Tile(t) => {
                                self.held = Some(HeldTile {
                                    data: t.tile,
                                    orig_st: t.st,
                                });
                            }
                            Message::End => {
                                debug_assert!(
                                    !self.started_padding && self.held.is_none(),
                                    "TiledReshape: End arrived mid-padding"
                                );
                                enqueue_now(&self.time, &self.output, Message::End);
                                self.time.incr_cycles(1);
                                return;
                            }
                            other => {
                                enqueue_now(&self.time, &self.output, other);
                                self.time.incr_cycles(1);
                                continue;
                            }
                        }
                    }
                    PeekResult::Nothing(t) => {
                        advance_on_nothing(&self.time, t);
                        continue;
                    }
                    PeekResult::Closed => {
                        panic!("TiledReshape: input channel closed without Message::End");
                    }
                }
            }

            let h = self.held.as_ref().copied().expect("held set after dequeue");
            let (out, consume) = self.step_held(&h);
            enqueue_now(&self.time, &self.output, Message::Tile(out));
            if consume {
                self.held = None;
            }
            self.time.incr_cycles(1);
        }
    }
}

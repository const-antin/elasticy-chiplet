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
    chunk_size: u16,
    num_cols: u8,
    num_rows: u8,
    pad_tile: Tile,
    input: Receiver<Message>,
    output: Sender<Message>,
    held: Option<HeldTile>,
    col_rank: u8,
    row_rank: u8,
    count_rank: u16,
    started_padding: bool,
    /// BSV `et > 0`: stream ended before the rank-3 grid was filled.
    pending_end: bool,
    /// Original input `st` for the tile that triggered padding (BSV final `st + 1`).
    padding_st: u8,
    last_input_st: u8,
    emit_end_next: bool,
}

impl TiledReshape {
    pub fn new(
        chunk_size: u16,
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
            pending_end: false,
            padding_st: 0,
            last_input_st: 0,
            emit_end_next: false,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }

    /// BSV corner cases where padding is not required (`st > 2 || et > 0` fast path).
    fn grid_at_boundary(&self) -> bool {
        let corner_a = self.col_rank == 0 && self.row_rank == 0 && self.count_rank == 0;
        let corner_b = self.col_rank + 1 == self.num_cols
            && self.row_rank + 1 == self.num_rows
            && self.count_rank + 1 == self.chunk_size;
        corner_a || corner_b
    }

    fn begin_padding(&mut self, orig_st: u8) {
        self.started_padding = true;
        self.padding_st = orig_st;
    }

    /// Emit one synthetic pad tile. Returns `true` when the padding walk is complete.
    fn step_pad(&mut self) -> (TaggedTile, bool) {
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
                st: self.padding_st.saturating_add(1),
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

        // BSV: st == 2 && et == 0 — chunk counter; reset row/col each such message.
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

        // BSV: st > 2 || et > 0 — padding / partial-tile walk.
        if !self.started_padding {
            // A held tile occupies this position. Origin is an empty boundary
            // only for End, not for a one-tile ragged group that still needs
            // chunk_size-1 padding tiles.
            if self.col_rank + 1 == self.num_cols
                && self.row_rank + 1 == self.num_rows
                && self.count_rank + 1 == self.chunk_size {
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
            self.begin_padding(st);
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

        // started_padding with held tile — emit synthetic pad tiles (BSV: Tag_Tile from pad_value).
        let (out, done) = self.step_pad();
        (out, done)
    }

    fn on_input_end(&mut self) {
        if self.grid_at_boundary() {
            self.emit_end_next = true;
            return;
        }
        self.pending_end = true;
        self.begin_padding(self.last_input_st);
    }
}

impl Context for TiledReshape {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            if self.emit_end_next {
                enqueue_now(&self.time, &self.output, Message::End);
                self.time.incr_cycles(1);
                return;
            }

            if self.held.is_none() && !self.started_padding {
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
                                self.on_input_end();
                                if self.emit_end_next {
                                    continue;
                                }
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

            let (out, consume) = if let Some(h) = self.held.as_ref().copied() {
                self.step_held(&h)
            } else {
                debug_assert!(
                    self.started_padding,
                    "TiledReshape: no held tile and not padding"
                );
                self.step_pad()
            };
            enqueue_now(&self.time, &self.output, Message::Tile(out));
            if consume {
                if let Some(h) = self.held.take() {
                    self.last_input_st = h.orig_st;
                }
            }
            if !self.started_padding && self.pending_end {
                self.pending_end = false;
                self.emit_end_next = true;
            }
            self.time.incr_cycles(1);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use dam::{simulation::{ProgramBuilder, InitializationOptionsBuilder, RunOptions},
              utility_contexts::GeneratorContext};
    use crate::hwsim::hwsim_df::test_utils::test_utils::Collector;
    use std::sync::{Arc, Mutex};

    fn tile(value: u128, st: u8) -> Message {
        Message::Tile(TaggedTile { tile: Tile { data: value , ..Default::default() }, st, t_st: 0 })
    }

    #[test]
    fn tiled_reshape_pads_ragged_groups_at_origin_with_backpressure() {
        for chunks in [2u16, 4, 8, 16] {
            let mut builder = ProgramBuilder::default();
            let (send, input) = builder.bounded(1);
            let (output, recv) = builder.bounded(1);
            let mut data = Vec::new();
            let mut expected = Vec::new();
            // Includes the former origin fast-path bug, aligned boundaries,
            // multiple chunks and consecutive invocations of the same op.
            for length in [1usize, 3, chunks as usize, chunks as usize + 1] {
                for i in 0..length {
                    data.push(tile((i + 1) as u128, if i + 1 == length { 3 } else { 2 }));
                }
                let padded = length.div_ceil(chunks as usize) * chunks as usize;
                for i in 0..padded {
                    let st = if i + 1 == padded { 4 }
                             else if (i + 1) % chunks as usize == 0 { 3 } else { 2 };
                    expected.push(tile(if i < length { (i + 1) as u128 } else { 0 }, st));
                }
            }
            data.push(Message::End);
            expected.push(Message::End);
            builder.add_child(GeneratorContext::new(move || Box::new(data.clone().into_iter()), send));
            builder.add_child(TiledReshape::new(chunks, 1, 1, Tile { data: 0 , ..Default::default() }, input, output));
            let actual = Arc::new(Mutex::new(Vec::new()));
            builder.add_child(Collector::new(recv, actual.clone()));
            let result = builder.initialize(InitializationOptionsBuilder::default().build().unwrap())
                .unwrap().run(RunOptions::default());
            assert!(result.passed());
            assert_eq!(*actual.lock().unwrap(), expected, "chunks={chunks}");
        }
    }
}

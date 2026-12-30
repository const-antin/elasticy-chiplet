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

// TODO(dfsim): the graph-IR TiledRetileStreamify now carries a `num_entries` field
// (physical input packing width - how many physical-tile entries are bundled into each
// incoming stream element), but this Context has no field or logic for it: `run()` just
// forwards tiles through unchanged (bumping `t.st` once) regardless of packing width.
// Design + implement the runtime behavior num_entries is meant to drive, then thread it
// through from prepack_df_sim.rs's DfTiledRetileStreamify::new call sites.
#[context_macro]
pub struct TiledRetileStreamify {
    stage_filter: u8,
    num_entries: usize,
    split_row: bool,
    out_granularity: usize,
    input: Receiver<Message>,
    output: Sender<Message>,
    col: u8,
}

impl TiledRetileStreamify {
    pub fn new(stage_filter: u8, input: Receiver<Message>, output: Sender<Message>) -> Self {
        Self::new_with_config(stage_filter, 0, true, 1, input, output)
    }

    pub fn new_with_entries(
        stage_filter: u8,
        num_entries: usize,
        input: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        Self::new_with_config(stage_filter, num_entries, true, 1, input, output)
    }

    pub fn new_with_config(
        stage_filter: u8,
        num_entries: usize,
        split_row: bool,
        out_granularity: usize,
        input: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            stage_filter,
            num_entries,
            split_row,
            out_granularity,
            input,
            output,
            col: 0,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for TiledRetileStreamify {
    fn init(&mut self) {}

    fn run(&mut self) {
        let is_split2d = self.num_entries > 0 && self.split_row && self.out_granularity <= 1;
        let mut row_buf: Vec<TaggedTile> = Vec::new();
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.input.dequeue(&self.time).unwrap().data;
                    let is_end = matches!(m, Message::End);
                    if let Message::Tile(mut t) = m {
                        let _ = self.stage_filter;
                        if is_split2d {
                            // Match hardware/rustsim RetileSplitRows (out_granularity <= 1):
                            // buffer the row of tiles until st >= 1, then replay `num_entries`
                            // times (row-major). Intermediate row boundaries emit `raw_st.min(2)`
                            // with `t_st = 0`; the final row preserves `(raw_st, raw_t_st)`.
                            let raw_st = t.st;
                            let raw_t_st = t.t_st;
                            row_buf.push(t);
                            if raw_st >= 1 {
                                let n_tok = row_buf.len();
                                let row_st = raw_st.min(2);
                                for b in 0..self.num_entries {
                                    let b_last = b + 1 == self.num_entries;
                                    for (idx, tile) in row_buf.iter().enumerate() {
                                        let t_last = idx + 1 == n_tok;
                                        let mut out_tile = tile.clone();
                                        out_tile.st = if t_last {
                                            if b_last { raw_st } else { row_st }
                                        } else {
                                            0
                                        };
                                        out_tile.t_st = if t_last && b_last { raw_t_st } else { 0 };
                                        if out_tile.st > 0 {
                                            self.col = self.col.wrapping_add(1);
                                        }
                                        enqueue_now(&self.time, &self.output, Message::Tile(out_tile));
                                        self.time.incr_cycles(1);
                                    }
                                }
                                row_buf.clear();
                            }
                            continue;
                        }
                        if self.num_entries > 0 {
                            let raw_st = t.st;
                            let raw_t_st = t.t_st;
                            for idx in 0..self.num_entries {
                                let last_slice = idx + 1 == self.num_entries;
                                let mut slice = t.clone();
                                slice.st = if !self.split_row {
                                    if last_slice { raw_st.max(2) } else { 2 }
                                } else if last_slice {
                                    raw_st
                                } else {
                                    0
                                };
                                slice.t_st = if last_slice { raw_t_st } else { 0 };
                                if slice.st > 0 {
                                    self.col = self.col.wrapping_add(1);
                                }
                                enqueue_now(&self.time, &self.output, Message::Tile(slice));
                                self.time.incr_cycles(1);
                            }
                            continue;
                        }
                        if t.st == 1 {
                            t.st = t.st.saturating_add(1);
                            self.col = self.col.wrapping_add(1);
                        }
                        enqueue_now(&self.time, &self.output, Message::Tile(t));
                    } else {
                        if is_end && is_split2d && !row_buf.is_empty() {
                            let n_tok = row_buf.len();
                            let last_raw_st = row_buf.last().map(|x| x.st).unwrap_or(0);
                            let last_raw_t_st = row_buf.last().map(|x| x.t_st).unwrap_or(0);
                            let row_st = last_raw_st.min(2);
                            for b in 0..self.num_entries {
                                let b_last = b + 1 == self.num_entries;
                                for (idx, tile) in row_buf.iter().enumerate() {
                                    let t_last = idx + 1 == n_tok;
                                    let mut out_tile = tile.clone();
                                    out_tile.st = if t_last {
                                        if b_last { last_raw_st } else { row_st }
                                    } else {
                                        0
                                    };
                                    out_tile.t_st = if t_last && b_last { last_raw_t_st } else { 0 };
                                    enqueue_now(&self.time, &self.output, Message::Tile(out_tile));
                                    self.time.incr_cycles(1);
                                }
                            }
                            row_buf.clear();
                        }
                        enqueue_now(&self.time, &self.output, m);
                    }
                    self.time.incr_cycles(1);
                    if is_end {
                        self.col = 0;
                        return;
                    }
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => {
                    panic!("TiledRetileStreamify: input channel closed without Message::End");
                }
            }
        }
    }
}

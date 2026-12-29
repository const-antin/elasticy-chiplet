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
    input: Receiver<Message>,
    output: Sender<Message>,
    col: u8,
}

impl TiledRetileStreamify {
    pub fn new(stage_filter: u8, input: Receiver<Message>, output: Sender<Message>) -> Self {
        Self::new_with_entries(stage_filter, 0, input, output)
    }

    pub fn new_with_entries(
        stage_filter: u8,
        num_entries: usize,
        input: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            stage_filter,
            num_entries,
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
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.input.dequeue(&self.time).unwrap().data;
                    let is_end = matches!(m, Message::End);
                    if let Message::Tile(mut t) = m {
                        let _ = self.stage_filter;
                        if self.num_entries > 0 {
                            let final_st = t.st.saturating_add(1);
                            for idx in 0..self.num_entries {
                                let mut slice = t.clone();
                                slice.st = if idx + 1 == self.num_entries { final_st } else { 0 };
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

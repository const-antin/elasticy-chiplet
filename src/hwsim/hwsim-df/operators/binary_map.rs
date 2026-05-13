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
    operators::{
        helpers::{advance_on_nothing, enqueue_now, wait_until},
        trace::trace_df_error,
    },
};

use crate::hwsim::hwsim_df::operators::types::BinaryTileFn;

#[context_macro]
pub struct BinaryMap {
    f: BinaryTileFn,
    /// When set (e.g. from pre-pack graph), mismatch errors are attributed in `HWSIM_DF_TRACE` JSONL.
    graph_trace_id: Option<u64>,
    in0: Receiver<Message>,
    in1: Receiver<Message>,
    output: Sender<Message>,
}

impl BinaryMap {
    pub fn new(
        f: BinaryTileFn,
        graph_trace_id: Option<u64>,
        in0: Receiver<Message>,
        in1: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            f,
            graph_trace_id,
            in0,
            in1,
            output,
            context_info: ContextInfo::default(),
        };
        s.in0.attach_receiver(&s);
        s.in1.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for BinaryMap {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match (self.in0.peek(), self.in1.peek()) {
                (PeekResult::Closed, _) | (_, PeekResult::Closed) => return,
                (PeekResult::Nothing(ta), _) => advance_on_nothing(&self.time, ta),
                (_, PeekResult::Nothing(tb)) => advance_on_nothing(&self.time, tb),
                (PeekResult::Something(ea), PeekResult::Something(eb)) => {
                    let tmax = ea.time.max(eb.time);
                    wait_until(&self.time, tmax);
                    let a = self.in0.dequeue(&self.time).unwrap().data;
                    let b = self.in1.dequeue(&self.time).unwrap().data;
                    let out = match (a, b) {
                        (Message::Tile(ta), Message::Tile(tb)) => {
                            if ta.st != tb.st || ta.end != tb.end {
                                trace_df_error(
                                    self.time.tick().time(),
                                    self.graph_trace_id,
                                    "binary_map_tile_meta_mismatch",
                                    &format!(
                                        "st {} vs {}, end {} vs {}",
                                        ta.st, tb.st, ta.end, tb.end
                                    ),
                                );
                            }
                            debug_assert_eq!(ta.st, tb.st);
                            debug_assert_eq!(ta.end, tb.end);
                            Message::Tile(TaggedTile {
                                tile: (self.f)(ta.tile, tb.tile),
                                st: ta.st,
                                t_st: ta.t_st,
                                end: ta.end,
                            })
                        }
                        (a, _) => a,
                    };
                    enqueue_now(&self.time, &self.output, out);
                    self.time.incr_cycles(1);
                }
            }
        }
    }
}

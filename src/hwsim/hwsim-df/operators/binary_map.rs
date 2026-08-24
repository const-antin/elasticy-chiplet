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
    /// `None`: both inputs' `st`/`t_st` must agree (checked, then `in0`'s
    /// used) — the original strict synchronized-combine behavior. `Some(0)`
    /// / `Some(1)`: the output's `st`/`t_st` come only from that input, with
    /// no check that the other agrees — for a `Scan` loop's first fold,
    /// where one input is `Select`'s loop-carried state (tokens not
    /// meaningful on their own) and the other is a real streamed operand.
    st_from_input: Option<usize>,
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
        Self::new_with_st_from_input(f, graph_trace_id, None, in0, in1, output)
    }

    pub fn new_with_st_from_input(
        f: BinaryTileFn,
        graph_trace_id: Option<u64>,
        st_from_input: Option<usize>,
        in0: Receiver<Message>,
        in1: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            f,
            graph_trace_id,
            st_from_input,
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
                (PeekResult::Closed, _) | (_, PeekResult::Closed) => {
                    panic!("BinaryMap: input channel closed without Message::End");
                }
                (PeekResult::Nothing(ta), _) => advance_on_nothing(&self.time, ta),
                (_, PeekResult::Nothing(tb)) => advance_on_nothing(&self.time, tb),
                (PeekResult::Something(ea), PeekResult::Something(eb)) => {
                    let tmax = ea.time.max(eb.time);
                    wait_until(&self.time, tmax);
                    let a = self.in0.dequeue(&self.time).unwrap().data;
                    let b = self.in1.dequeue(&self.time).unwrap().data;
                    let out = match (a, b) {
                        (Message::End, Message::End) => {
                            enqueue_now(&self.time, &self.output, Message::End);
                            self.time.incr_cycles(1);
                            return;
                        }
                        (Message::End, _) | (_, Message::End) => {
                            trace_df_error(
                                self.time.tick().time(),
                                self.graph_trace_id,
                                "binary_map_end_desync",
                                "one input ended before the other",
                            );
                            panic!("BinaryMap: streams desynchronised at End");
                        }
                        (Message::Tile(ta), Message::Tile(tb)) => {
                            // `st` comes from the designated operand, but
                            // `t_st` takes the MAX of both. A Scan fold sets
                            // `st_from_input = 1` because the loop-carried
                            // state's *physical* tokens are meaningless --
                            // but its *logical* token carries the level the
                            // loop itself added (see `Select`), and that must
                            // survive to reach `TakeLast`. Taking the max
                            // keeps the streamed operand's own logical levels
                            // and adds the loop's on top.
                            let (st, t_st) = match self.st_from_input {
                                Some(0) => (ta.st, ta.t_st.max(tb.t_st)),
                                Some(1) => (tb.st, ta.t_st.max(tb.t_st)),
                                Some(other) => panic!(
                                    "BinaryMap: st_from_input index {other} out of range (only 0/1)"
                                ),
                                None => {
                                    if ta.st != tb.st {
                                        trace_df_error(
                                            self.time.tick().time(),
                                            self.graph_trace_id,
                                            "binary_map_tile_meta_mismatch",
                                            &format!(
                                                "st {} vs {}",
                                                ta.st, tb.st
                                            ),
                                        );
                                    }
                                    debug_assert_eq!(ta.st, tb.st);
                                    (ta.st, ta.t_st)
                                }
                            };
                            Message::Tile(TaggedTile {
                                tile: (self.f)(ta.tile, tb.tile),
                                st,
                                t_st,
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

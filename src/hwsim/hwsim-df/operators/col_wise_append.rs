#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
//!
//! Stub for the graph [`crate::hwsim::graph::nodes::ColWiseAppend`] node: consumes one
//! [`Message`] from each of `tensor` / `vector` / `index` per step and forwards `tensor`'s
//! tile unchanged. Data content is not modeled (see `crate::hwsim::hwsim_df::data::Tile`);
//! this only reproduces the tile-wise consumption/timing semantics of a 3-input append.
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::hwsim_df::{
    data::Message,
    operators::{
        helpers::{advance_on_nothing, enqueue_now, wait_until},
        trace::trace_df_error,
    },
};

#[context_macro]
pub struct ColWiseAppend {
    /// When set (e.g. from pre-pack graph), mismatch errors are attributed in `HWSIM_DF_TRACE` JSONL.
    graph_trace_id: Option<u64>,
    tensor: Receiver<Message>,
    vector: Receiver<Message>,
    index: Receiver<Message>,
    output: Sender<Message>,
}

impl ColWiseAppend {
    pub fn new(
        graph_trace_id: Option<u64>,
        tensor: Receiver<Message>,
        vector: Receiver<Message>,
        index: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            graph_trace_id,
            tensor,
            vector,
            index,
            output,
            context_info: ContextInfo::default(),
        };
        s.tensor.attach_receiver(&s);
        s.vector.attach_receiver(&s);
        s.index.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for ColWiseAppend {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match (self.tensor.peek(), self.vector.peek(), self.index.peek()) {
                (PeekResult::Closed, _, _)
                | (_, PeekResult::Closed, _)
                | (_, _, PeekResult::Closed) => {
                    panic!("ColWiseAppend: input channel closed without Message::End");
                }
                (PeekResult::Nothing(t), _, _) => advance_on_nothing(&self.time, t),
                (_, PeekResult::Nothing(t), _) => advance_on_nothing(&self.time, t),
                (_, _, PeekResult::Nothing(t)) => advance_on_nothing(&self.time, t),
                (
                    PeekResult::Something(et),
                    PeekResult::Something(ev),
                    PeekResult::Something(ei),
                ) => {
                    let tmax = et.time.max(ev.time).max(ei.time);
                    wait_until(&self.time, tmax);
                    let t = self.tensor.dequeue(&self.time).unwrap().data;
                    let v = self.vector.peek_next(&self.time).unwrap().data;
                    let ix = self.index.peek_next(&self.time).unwrap().data;

                    let out: Message = match (t, v, ix) {
                        (Message::End, Message::End, Message::End) => {
                            enqueue_now(&self.time, &self.output, Message::End);
                            self.time.incr_cycles(1);
                            return;
                        }
                        (Message::End, _, _) | (_, Message::End, _) | (_, _, Message::End) => {
                            trace_df_error(
                                self.time.tick().time(),
                                self.graph_trace_id,
                                "col_wise_append_end_desync",
                                "one input ended before the others",
                            );
                            panic!("ColWiseAppend: streams desynchronised at End");
                            return;
                        }
                        (Message::Tile(tt), _, _) => Message::Tile(tt),
                        (a, _, _) => a,
                    };
                    enqueue_now(&self.time, &self.output, out);
                    match out {
                        Message::Tile(tagged_tile) => {
                            if tagged_tile.st >= 2 {
                                
                                let vector_done = false;
                                while !vector_done {
                                    let v_next = self.vector.dequeue(&self.time).unwrap().data;
                                    match v_next {
                                        Message::Tile(v_tile) => {
                                            if v_tile.st >= 2 {
                                                break;
                                            }
                                        }
                                        Message::End => {
                                            trace_df_error(
                                                self.time.tick().time(),
                                                self.graph_trace_id,
                                                "col_wise_append_vector_end_desync",
                                                "vector input ended before tensor",
                                            );
                                            panic!("ColWiseAppend: vector stream ended before tensor");
                                        }
                                        _ => {}
                                    }
                                }
                                self.index.dequeue(&self.time).unwrap();
                            }
                        }
                        _ => { println!("ColWiseAppend: unexpected non-tile message {:?}", out); }
                    }

                    self.time.incr_cycles(1);
                }
            }
        }
    }
}

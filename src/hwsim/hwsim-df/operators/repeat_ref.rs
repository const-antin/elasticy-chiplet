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
pub struct RepeatRef {
    rank: u8,
    data: Receiver<Message>,
    rf: Receiver<Message>,
    output: Sender<Message>,
}

impl RepeatRef {
    pub fn new(
        rank: u8,
        data: Receiver<Message>,
        rf: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            rank,
            data,
            rf,
            output,
            context_info: ContextInfo::default(),
        };
        s.data.attach_receiver(&s);
        s.rf.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for RepeatRef {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match (self.data.peek(), self.rf.peek()) {
                (PeekResult::Closed, _) | (_, PeekResult::Closed) => return,
                (PeekResult::Nothing(t), _) => advance_on_nothing(&self.time, t),
                (_, PeekResult::Nothing(t)) => advance_on_nothing(&self.time, t),
                (PeekResult::Something(ed), PeekResult::Something(er)) => {
                    wait_until(&self.time, ed.time.max(er.time));
                    let d_head = ed.data;
                    let Message::Tile(tr) = er.data else {
                        // Ref or End on the ref channel — skip.
                        self.time.incr_cycles(1);
                        continue;
                    };
                    let ref_st = tr.st;
                    if ref_st < self.rank {
                        // BSV: drop ref only; data stays in the channel.
                        self.rf.dequeue(&self.time).unwrap();
                    } else if ref_st == self.rank {
                        // BSV: emit, dequeue ref only; data not accepted.
                        let out = match d_head {
                            Message::Tile(mut td) => {
                                td.st = 0;
                                td.end = false;
                                Message::Tile(td)
                            }
                            Message::Ref(mut r) => {
                                r.st = 0;
                                r.stop = false;
                                r.end = false;
                                r.dealloc = false;
                                Message::Ref(r)
                            }
                            Message::End => Message::End,
                        };
                        enqueue_now(&self.time, &self.output, out);
                        self.rf.dequeue(&self.time).unwrap();
                    } else {
                        // ref_st > rank: dequeue both streams.
                        let d = self.data.dequeue(&self.time).unwrap().data;
                        self.rf.dequeue(&self.time).unwrap();
                        let out = match d {
                            Message::Tile(mut td) => {
                                td.st = td.st.saturating_add(1);
                                Message::Tile(td)
                            }
                            Message::Ref(mut r) => {
                                r.st = r.st.saturating_add(1);
                                r.stop = true;
                                Message::Ref(r)
                            }
                            Message::End => Message::End,
                        };
                        enqueue_now(&self.time, &self.output, out);
                    }
                    self.time.incr_cycles(1);
                }
            }
        }
    }
}

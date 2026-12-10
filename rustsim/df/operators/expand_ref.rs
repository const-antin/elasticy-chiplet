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
pub struct ExpandRef {
    expand_rank: u8,
    data: Receiver<Message>,
    rf: Receiver<Message>,
    output: Sender<Message>,
}

impl ExpandRef {
    pub fn new(
        expand_rank: u8,
        data: Receiver<Message>,
        rf: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            expand_rank,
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

impl Context for ExpandRef {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match (self.data.peek(), self.rf.peek()) {
                (PeekResult::Closed, _) | (_, PeekResult::Closed) => {
                    panic!("ExpandRef: input channel closed without Message::End");
                }
                (PeekResult::Nothing(t), _) => advance_on_nothing(&self.time, t),
                (_, PeekResult::Nothing(t)) => advance_on_nothing(&self.time, t),
                (PeekResult::Something(ed), PeekResult::Something(er)) => {
                    wait_until(&self.time, ed.time.max(er.time));
                    if matches!(ed.data, Message::End) || matches!(er.data, Message::End) {
                        // Drain both streams until each delivers End.
                        let mut data_done = matches!(ed.data, Message::End);
                        let mut rf_done = matches!(er.data, Message::End);
                        if data_done {
                            self.data.dequeue(&self.time).unwrap();
                        }
                        if rf_done {
                            self.rf.dequeue(&self.time).unwrap();
                        }
                        while !data_done {
                            match self.data.peek() {
                                PeekResult::Closed => {
                                    panic!("ExpandRef: data closed without Message::End");
                                }
                                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                                PeekResult::Something(e) => {
                                    wait_until(&self.time, e.time);
                                    let m = self.data.dequeue(&self.time).unwrap().data;
                                    if matches!(m, Message::End) {
                                        data_done = true;
                                    }
                                }
                            }
                        }
                        while !rf_done {
                            match self.rf.peek() {
                                PeekResult::Closed => {
                                    panic!("ExpandRef: rf closed without Message::End");
                                }
                                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                                PeekResult::Something(e) => {
                                    wait_until(&self.time, e.time);
                                    let m = self.rf.dequeue(&self.time).unwrap().data;
                                    if matches!(m, Message::End) {
                                        rf_done = true;
                                    }
                                }
                            }
                        }
                        enqueue_now(&self.time, &self.output, Message::End);
                        self.time.incr_cycles(1);
                        return;
                    }
                    let d_head = ed.data;
                    let Message::Tile(tr) = er.data else {
                        self.rf.dequeue(&self.time).unwrap();
                        self.time.incr_cycles(1);
                        continue;
                    };
                    let consume = tr.st >= self.expand_rank;
                    let out = match d_head {
                        Message::Tile(td) => Message::Tile(TaggedTile {
                            tile: td.tile,
                            st: tr.st,
                            t_st: td.t_st,
                        }),
                        Message::Ref(r) => Message::Ref(Ref {
                            id: r.id,
                            st: r.st,
                            t_st: r.t_st,
                            stop: consume,
                            dealloc: if consume { r.dealloc } else { false },
                        }),
                        Message::End => Message::End,
                    };
                    enqueue_now(&self.time, &self.output, out);
                    // BSV: ref always advances on output ack; data only when consume_data.
                    self.rf.dequeue(&self.time).unwrap();
                    if consume {
                        self.data.dequeue(&self.time).unwrap();
                    }
                    self.time.incr_cycles(1);
                }
            }
        }
    }
}

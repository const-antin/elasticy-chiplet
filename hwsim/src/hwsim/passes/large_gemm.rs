//! DAM [`Context`] for a large-GEMM tile — prepack df-sim stub (passthrough on `out_c`).
use dam::{
    channel::{Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::hwsim_df::{
    data::Message,
    operators::helpers::enqueue_now,
};

// --- LargeGemmNode (stub passthrough + systolic cascade forwards) --------------

#[context_macro]
pub struct LargeGemmNode {
    in_a: Vec<Receiver<Message>>,
    in_b: Vec<Receiver<Message>>,
    out_c: Vec<Sender<Message>>,
}

impl LargeGemmNode {
    pub fn new(
        in_a: Vec<Receiver<Message>>,
        in_b: Vec<Receiver<Message>>,
        out_c: Vec<Sender<Message>>,
    ) -> Self {
        // Can't use `self` (the instance) in an associated function, so we must perform the attachment *after* construction.
        // Create the struct first, then attach channels using a mutable reference.
        let mut node = Self { in_a, in_b, out_c, context_info: ContextInfo::default() };
        for r in &node.in_a {
            r.attach_receiver(&node);
        }
        for r in &node.in_b {
            r.attach_receiver(&node);
        }
        for o in &node.out_c {
            o.attach_sender(&node);
        }
        node
    }
}

impl Context for LargeGemmNode {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            for i in 0..self.in_a.len() {
                let all_a = self.in_a.iter().map(|r| r.dequeue(&self.time).unwrap().data).collect::<Vec<_>>();
                let all_b = self.in_b.iter().map(|r| r.dequeue(&self.time).unwrap().data).collect::<Vec<_>>();
                for (i, out) in self.out_c.iter().enumerate() {
                    enqueue_now(&self.time, out, all_b[i].clone());
                }
            } 
        }
    }
}
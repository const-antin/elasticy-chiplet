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

use crate::hwsim::hwsim_df::operators::types::UnaryTileFn;

/// Exact operations on the scalar U64 routing path only.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum ScalarUnaryOp { ToConst(u64), MulConstant(u64) }
impl ScalarUnaryOp {
    pub fn apply(self, tile: Tile) -> Tile {
        Tile { data: match self {
            Self::ToConst(value) => value,
            Self::MulConstant(value) => (tile.data as u64).wrapping_mul(value),
        } as u128 , ..Default::default() }
    }
}

// --- UnaryMap / BinaryMap -------------------------------------------------

#[context_macro]
pub struct UnaryMap {
    f: UnaryTileFn,
    scalar: Option<ScalarUnaryOp>,
    input: Receiver<Message>,
    output: Sender<Message>,
}

impl UnaryMap {
    pub fn new_scalar(op: ScalarUnaryOp, input: Receiver<Message>, output: Sender<Message>) -> Self {
        let mut context = Self::new(|tile| tile, input, output);
        context.scalar = Some(op);
        context
    }
    pub fn new(f: UnaryTileFn, input: Receiver<Message>, output: Sender<Message>) -> Self {
        let s = Self {
            f,
            scalar: None,
            input,
            output,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for UnaryMap {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let data = self.input.dequeue(&self.time).unwrap().data;
                    let is_end = matches!(data, Message::End);
                    let out = match data {
                        Message::Tile(mut t) => {
                            t.tile = self.scalar.map_or_else(|| (self.f)(t.tile), |op| op.apply(t.tile));
                            Message::Tile(t)
                        }
                        o => o,
                    };
                    enqueue_now(&self.time, &self.output, out);
                    self.time.incr_cycles(1);
                    if is_end {
                        return;
                    }
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => {
                    panic!("UnaryMap: input channel closed without Message::End");
                }
            }
        }
    }
}

#[cfg(test)]
mod scalar_routing_tests {
    use super::*;
    use dam::{simulation::{ProgramBuilder, InitializationOptionsBuilder, RunOptions}, utility_contexts::GeneratorContext};
    use crate::hwsim::hwsim_df::test_utils::test_utils::Collector;
    use std::sync::{Arc, Mutex};
    #[test]
    fn scalar_metadata_unary_preserves_tokens_and_end() {
        let mut pb = ProgramBuilder::default();
        let (s0,r0) = pb.bounded(1); let (s1,r1) = pb.bounded(1); let (s2,r2) = pb.bounded(1);
        let input = vec![Message::Tile(TaggedTile { tile: Tile { data: 99 , ..Default::default() }, st: 2, t_st: 3 }), Message::End];
        pb.add_child(GeneratorContext::new(move || Box::new(input.clone().into_iter()),s0));
        pb.add_child(UnaryMap::new_scalar(ScalarUnaryOp::ToConst(7),r0,s1));
        pb.add_child(UnaryMap::new_scalar(ScalarUnaryOp::MulConstant(4),r1,s2));
        let got = Arc::new(Mutex::new(Vec::new())); pb.add_child(Collector::new(r2,got.clone()));
        assert!(pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap().run(RunOptions::default()).passed());
        assert_eq!(*got.lock().unwrap(),vec![Message::Tile(TaggedTile {tile:Tile {data:28, ..Default::default() },st:2,t_st:3}),Message::End]);
        assert_eq!(ScalarUnaryOp::MulConstant(2).apply(Tile {data:u64::MAX as u128, ..Default::default() }).data,u64::MAX.wrapping_mul(2) as u128);
    }
}

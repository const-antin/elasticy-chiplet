//! Dynamic scalar counts, matching HwSimCounter's Tag_FlatMapCounter mode.
use dam::{channel::{Receiver, Sender}, context::Context, dam_macros::context_macro, structures::ContextInfo};
use crate::hwsim::hwsim_df::data::{Message, TaggedTile, Tile};
use super::helpers::enqueue_now;

#[context_macro]
pub struct FlatmapCounter { input: Receiver<Message>, output: Sender<Message> }
impl FlatmapCounter {
    pub fn new(input: Receiver<Message>, output: Sender<Message>) -> Self {
        let ctx = Self { input, output, context_info: ContextInfo::default() };
        ctx.input.attach_receiver(&ctx); ctx.output.attach_sender(&ctx); ctx
    }
}
impl Context for FlatmapCounter {
    fn init(&mut self) {}
    fn run(&mut self) {
        loop {
            match self.input.dequeue(&self.time).expect("FlatmapCounter missing End").data {
                Message::End => {
                    enqueue_now(&self.time, &self.output, Message::End);
                    return;
                }
                Message::Tile(trigger) => {
                    // Hardware decodes the low sixteen payload bits as the count.
                    let count = trigger.tile.data as u16;
                    let stop = trigger.st.checked_add(1).expect("FlatmapCounter stop overflow");
                    for index in 0..count {
                        enqueue_now(&self.time, &self.output, Message::Tile(TaggedTile {
                            tile: Tile { data: index as u128 , ..Default::default() },
                            st: if index + 1 == count { stop } else { 0 },
                            t_st: trigger.t_st,
                        }));
                        self.time.incr_cycles(1);
                    }
                }
                _ => panic!("FlatmapCounter expects scalar tile counts"),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use dam::{simulation::{ProgramBuilder, InitializationOptionsBuilder, RunOptions}, utility_contexts::GeneratorContext};
    use crate::hwsim::hwsim_df::test_utils::test_utils::Collector;
    use std::sync::{Arc, Mutex};
    fn tile(data: u128, st: u8, t_st: u8) -> Message { Message::Tile(TaggedTile { tile: Tile { data , ..Default::default() }, st, t_st }) }
    fn run(input: Vec<Message>) -> Vec<Message> {
        let mut pb = ProgramBuilder::default();
        let (is, ir) = pb.bounded(1); let (os, or) = pb.bounded(1);
        pb.add_child(GeneratorContext::new(move || Box::new(input.clone().into_iter()), is));
        let got = Arc::new(Mutex::new(Vec::new()));
        pb.add_child(Collector::new(or, got.clone())); pb.add_child(FlatmapCounter::new(ir, os));
        let summary = pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap().run(RunOptions::default());
        assert!(summary.passed());
        let result = got.lock().unwrap().clone(); result
    }
    #[test]
    fn flatmap_counter_dynamic_counts_preserve_logical_stops() {
        let actual = run(vec![tile(3, 0, 2), tile(2, 1, 3), tile(4, 2, 4), Message::End]);
        assert_eq!(actual, vec![tile(0,0,2),tile(1,0,2),tile(2,1,2),tile(0,0,3),tile(1,2,3),tile(0,0,4),tile(1,0,4),tile(2,0,4),tile(3,3,4),Message::End]);
    }
    #[test]
    fn flatmap_counter_empty_and_zero_counts() {
        assert_eq!(run(vec![Message::End]), vec![Message::End]);
        assert_eq!(run(vec![tile(0,0,0),tile(1,1,2),Message::End]), vec![tile(0,2,2),Message::End]);
    }
}

#![allow(unused_imports)]

//! [`StepParallelize`] — the dual of [`super::step_deparallelize::StepDeparallelize`]: fans one
//! input stream out across `parallel_factor` output lanes. Every dequeued message is forwarded
//! unchanged to the **current** output lane; the node holds that lane until it has forwarded a
//! `Tile`/`Ref` with `st >= rank` a total of `switch_cycles[current]` times, then advances to the
//! next lane, round-robin (`0, 1, …, parallel_factor − 1, 0, …`). `switch_cycles == [1; N]`
//! (uniform) reproduces plain single-shot round-robin fan-out.
//!
//! On `Message::End`, broadcasts `Message::End` to every output lane and returns.

use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::hwsim_df::{
    data::Message,
    operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
};

#[context_macro]
pub struct StepParallelize {
    data_input: Receiver<Message>,
    outputs: Vec<Sender<Message>>,
    parallel_factor: usize,
    rank: u8,
    switch_cycles: Vec<usize>,
    current: usize,
    hits: usize,
}

impl StepParallelize {
    pub fn new(
        data_input: Receiver<Message>,
        outputs: Vec<Sender<Message>>,
        parallel_factor: usize,
        rank: u8,
        switch_cycles: Vec<usize>,
    ) -> Self {
        assert!(
            parallel_factor >= 2,
            "StepParallelize: parallel_factor must be >= 2, got {parallel_factor}"
        );
        assert_eq!(
            outputs.len(),
            parallel_factor,
            "StepParallelize: outputs.len() must equal parallel_factor"
        );
        assert_eq!(
            switch_cycles.len(),
            parallel_factor,
            "StepParallelize: switch_cycles.len() must equal parallel_factor"
        );
        let s = Self {
            data_input,
            outputs,
            parallel_factor,
            rank,
            switch_cycles,
            current: 0,
            hits: 0,
            context_info: ContextInfo::default(),
        };
        s.data_input.attach_receiver(&s);
        s.outputs.iter().for_each(|o| o.attach_sender(&s));
        s
    }
}

#[inline]
fn message_st(msg: &Message) -> u8 {
    match msg {
        Message::Tile(t) => t.st,
        Message::Ref(r) => r.st,
        Message::End => unreachable!("message_st called on Message::End"),
    }
}

impl Context for StepParallelize {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match self.data_input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.data_input.dequeue(&self.time).unwrap().data;
                    if matches!(m, Message::End) {
                        for o in &self.outputs {
                            enqueue_now(&self.time, o, Message::End);
                        }
                        self.time.incr_cycles(1);
                        return;
                    }
                    let st = message_st(&m);
                    let k = self.current;
                    enqueue_now(&self.time, &self.outputs[k], m);
                    if st >= self.rank {
                        self.hits += 1;
                        if self.hits >= self.switch_cycles[k] {
                            self.hits = 0;
                            self.current = (k + 1) % self.parallel_factor;
                        }
                    }
                    self.time.incr_cycles(1);
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => {
                    panic!("StepParallelize: data_input closed without Message::End");
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use dam::channel::Receiver;
    use dam::simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions};
    use dam::structures::ContextInfo;
    use dam::utility_contexts::GeneratorContext;

    use crate::hwsim::hwsim_df::data::{TaggedTile, Tile};

    fn tile_msg(data: u128, st: u8) -> Message {
        Message::Tile(TaggedTile {
            tile: Tile { data , ..Default::default() },
            st,
            t_st: 0,
        })
    }

    fn strip_trailing_end(msgs: &[Message]) -> Vec<Message> {
        assert!(matches!(msgs.last(), Some(Message::End)));
        msgs[..msgs.len() - 1].to_vec()
    }

    fn data_then_end(data: Vec<Message>) -> Box<dyn Iterator<Item = Message>> {
        Box::new(data.into_iter().chain(std::iter::once(Message::End)))
    }

    fn tile_data(m: &Message) -> u128 {
        match m {
            Message::Tile(t) => t.tile.data,
            _ => panic!("expected Tile"),
        }
    }

    #[dam::dam_macros::context_macro]
    struct Collector {
        input: Receiver<Message>,
        collected: std::sync::Arc<std::sync::Mutex<Vec<Message>>>,
    }

    impl Collector {
        fn new(
            input: Receiver<Message>,
            collected: std::sync::Arc<std::sync::Mutex<Vec<Message>>>,
        ) -> Self {
            let s = Self {
                input,
                collected,
                context_info: ContextInfo::default(),
            };
            s.input.attach_receiver(&s);
            s
        }
    }

    impl dam::context::Context for Collector {
        fn init(&mut self) {}
        fn run(&mut self) {
            loop {
                match self.input.dequeue(&self.time) {
                    Ok(el) => {
                        self.collected.lock().unwrap().push(el.data);
                        self.time.incr_cycles(1);
                    }
                    Err(_) => return,
                }
            }
        }
    }

    /// `switch_cycles == [1, 1]`: switches lane on every `st >= rank` tile — plain round-robin.
    #[test]
    fn step_parallelize_uniform_switch_cycles_is_plain_round_robin() {
        let mut pb = ProgramBuilder::default();
        let (s_in, r_in) = pb.unbounded();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();

        let rank = 2u8;
        pb.add_child(GeneratorContext::new(
            move || {
                data_then_end(vec![
                    tile_msg(0, 0),
                    tile_msg(1, 2),
                    tile_msg(2, 0),
                    tile_msg(3, 2),
                ])
            },
            s_in,
        ));

        let c0 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let c1 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r0, c0.clone()));
        pb.add_child(Collector::new(r1, c1.clone()));
        pb.add_child(StepParallelize::new(r_in, vec![s0, s1], 2, rank, vec![1, 1]));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v0 = strip_trailing_end(&c0.lock().unwrap());
        let v1 = strip_trailing_end(&c1.lock().unwrap());
        assert_eq!(v0.iter().map(tile_data).collect::<Vec<_>>(), vec![0, 1]);
        assert_eq!(v1.iter().map(tile_data).collect::<Vec<_>>(), vec![2, 3]);
    }

    /// `switch_cycles == [2, 1]`: lane 0 holds for two `st >= rank` groups before switching, lane
    /// 1 switches after one.
    #[test]
    fn step_parallelize_holds_lane_for_switch_cycles_groups() {
        let mut pb = ProgramBuilder::default();
        let (s_in, r_in) = pb.unbounded();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();

        let rank = 2u8;
        // Groups (each ends in st=2): [0], [1], [2], [3] — lane 0 takes the first TWO groups
        // (0 and 1) before switching to lane 1, which takes group 2, then back to lane 0 for
        // group 3.
        pb.add_child(GeneratorContext::new(
            move || {
                data_then_end(vec![
                    tile_msg(0, 2),
                    tile_msg(1, 2),
                    tile_msg(2, 2),
                    tile_msg(3, 2),
                ])
            },
            s_in,
        ));

        let c0 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let c1 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r0, c0.clone()));
        pb.add_child(Collector::new(r1, c1.clone()));
        pb.add_child(StepParallelize::new(r_in, vec![s0, s1], 2, rank, vec![2, 1]));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v0 = strip_trailing_end(&c0.lock().unwrap());
        let v1 = strip_trailing_end(&c1.lock().unwrap());
        assert_eq!(v0.iter().map(tile_data).collect::<Vec<_>>(), vec![0, 1, 3]);
        assert_eq!(v1.iter().map(tile_data).collect::<Vec<_>>(), vec![2]);
    }

    /// Tiles with `st < rank` never trigger a switch, even across many of them — the lane is held
    /// until a qualifying `st >= rank` tile actually arrives.
    #[test]
    fn step_parallelize_never_switches_below_rank() {
        let mut pb = ProgramBuilder::default();
        let (s_in, r_in) = pb.unbounded();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();

        let rank = 3u8;
        pb.add_child(GeneratorContext::new(
            move || {
                data_then_end(vec![
                    tile_msg(0, 0),
                    tile_msg(1, 1),
                    tile_msg(2, 0),
                    tile_msg(3, 3),
                ])
            },
            s_in,
        ));

        let c0 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let c1 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r0, c0.clone()));
        pb.add_child(Collector::new(r1, c1.clone()));
        pb.add_child(StepParallelize::new(r_in, vec![s0, s1], 2, rank, vec![1, 1]));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v0 = strip_trailing_end(&c0.lock().unwrap());
        let v1 = strip_trailing_end(&c1.lock().unwrap());
        assert_eq!(v0.iter().map(tile_data).collect::<Vec<_>>(), vec![0, 1, 2, 3]);
        assert!(v1.is_empty());
    }
}

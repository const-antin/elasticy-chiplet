#![allow(unused_imports)]

//! [`StepDeparallelize`] — the dual of [`super::step_parallelize::StepParallelize`]: merges
//! `parallel_factor` input lanes into one output stream. Unlike [`super::serialize::Serialize`]
//! (which locksteps a full row across every lane in the same step), this **locks onto one lane at
//! a time**: it keeps dequeuing and forwarding messages from the current lane until it has
//! forwarded a `Tile`/`Ref` with `st >= rank` a total of `switch_cycles[current]` times, then
//! advances to the next lane, round-robin (`0, 1, …, parallel_factor − 1, 0, …`, skipping any lane
//! that has already delivered its `Message::End`). `switch_cycles == [1; N]` (uniform) reproduces
//! plain single-shot round-robin behavior.
//!
//! Every forwarded `Tile`/`Ref` has its `st` clipped to `min(st, rank)`, so downstream consumers
//! never see a stop-token rank deeper than this node's own — including the very last message of
//! the whole merged stream, which is clipped like any other rather than promoted.
//!
//! Ending is a synchronized N:1 join per the project's End-propagation contract: `Message::End`
//! must be observed on every lane (forcing an advance to the next lane even if the current lane
//! never accumulated `switch_cycles[current]` qualifying tiles) before a single `Message::End` is
//! emitted downstream.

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
pub struct StepDeparallelize {
    data_inputs: Vec<Receiver<Message>>,
    output: Sender<Message>,
    parallel_factor: usize,
    rank: u8,
    switch_cycles: Vec<usize>,
    ended: Vec<bool>,
    current: usize,
    hits: usize,
}

impl StepDeparallelize {
    pub fn new(
        data_inputs: Vec<Receiver<Message>>,
        output: Sender<Message>,
        parallel_factor: usize,
        rank: u8,
        switch_cycles: Vec<usize>,
    ) -> Self {
        assert!(
            parallel_factor >= 2,
            "StepDeparallelize: parallel_factor must be >= 2, got {parallel_factor}"
        );
        assert_eq!(
            data_inputs.len(),
            parallel_factor,
            "StepDeparallelize: data_inputs.len() must equal parallel_factor"
        );
        assert_eq!(
            switch_cycles.len(),
            parallel_factor,
            "StepDeparallelize: switch_cycles.len() must equal parallel_factor"
        );
        let s = Self {
            data_inputs,
            output,
            parallel_factor,
            rank,
            switch_cycles,
            ended: vec![false; parallel_factor],
            current: 0,
            hits: 0,
            context_info: ContextInfo::default(),
        };
        s.data_inputs.iter().for_each(|r| r.attach_receiver(&s));
        s.output.attach_sender(&s);
        s
    }

    /// Next lane at or after `from` (round-robin) that hasn't delivered its `Message::End`.
    fn next_open_lane(&self, from: usize) -> usize {
        (0..self.parallel_factor)
            .map(|off| (from + off) % self.parallel_factor)
            .find(|&k| !self.ended[k])
            .expect("StepDeparallelize: next_open_lane called with every lane already ended")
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

#[inline]
fn with_st(msg: Message, st: u8) -> Message {
    match msg {
        Message::Tile(mut t) => {
            t.st = st;
            Message::Tile(t)
        }
        Message::Ref(mut r) => {
            r.st = st;
            Message::Ref(r)
        }
        Message::End => unreachable!("with_st called on Message::End"),
    }
}

impl Context for StepDeparallelize {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            let k = self.current;
            match self.data_inputs[k].peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.data_inputs[k].dequeue(&self.time).unwrap().data;
                    if matches!(m, Message::End) {
                        self.ended[k] = true;
                        if self.ended.iter().all(|&e| e) {
                            enqueue_now(&self.time, &self.output, Message::End);
                            self.time.incr_cycles(1);
                            return;
                        }
                        self.hits = 0;
                        self.current = self.next_open_lane((k + 1) % self.parallel_factor);
                        self.time.incr_cycles(1);
                        continue;
                    }
                    let st = message_st(&m);
                    self.time.incr_cycles(1);
                    if st >= self.rank {
                        self.hits += 1;
                        if self.hits >= self.switch_cycles[k] {
                            self.hits = 0;
                            // This lane's group is done — hand off to the next open lane.
                            self.current = self.next_open_lane((k + 1) % self.parallel_factor);
                        }
                    }
                    enqueue_now(&self.time, &self.output, with_st(m, st.min(self.rank)));
                    // Otherwise stay locked onto lane `k` for the next iteration.
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => {
                    panic!("StepDeparallelize: input lane {k} closed without Message::End");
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

    fn tile_st(m: &Message) -> u8 {
        match m {
            Message::Tile(t) => t.st,
            _ => panic!("expected Tile"),
        }
    }

    /// Each lane sends one group of two tiles ending in `st >= rank`. The node should forward a
    /// whole group from a lane (locking onto it) before switching, so output is grouped, not
    /// interleaved tile-by-tile.
    #[test]
    fn step_deparallelize_locks_onto_a_lane_until_stop_rank() {
        let mut pb = ProgramBuilder::default();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile_msg(10, 0), tile_msg(11, 2)]),
            s0,
        ));
        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile_msg(20, 0), tile_msg(21, 2)]),
            s1,
        ));

        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        pb.add_child(StepDeparallelize::new(vec![r0, r1], s_out, 2, 2, vec![1, 1]));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = strip_trailing_end(&got.lock().unwrap());
        let expect: [u128; 4] = [10, 11, 20, 21];
        assert_eq!(v.len(), expect.len());
        for (i, &e) in expect.iter().enumerate() {
            assert_eq!(tile_data(&v[i]), e, "data mismatch at output index {i}");
        }
        assert_eq!(tile_st(&v[1]), 2);
        assert_eq!(tile_st(&v[3]), 2);
    }

    /// Three lanes, each with a two-tile group (`st` sequence `0, 3`, `rank = 3`): the node locks
    /// onto lane 0 for its whole group before moving to lane 1, then lane 2, then wraps to lane 0
    /// again — but by then every lane is exhausted, so it terminates. Output is grouped
    /// (`0,3,1,4,2,5`), not tile-by-tile interleaved (`0,1,2,3,4,5`).
    #[test]
    fn step_deparallelize_three_lanes_locks_per_group() {
        let mut pb = ProgramBuilder::default();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();
        let (s2, r2) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile_msg(0, 0), tile_msg(3, 3)]),
            s0,
        ));
        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile_msg(1, 0), tile_msg(4, 3)]),
            s1,
        ));
        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile_msg(2, 0), tile_msg(5, 3)]),
            s2,
        ));

        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        pb.add_child(StepDeparallelize::new(vec![r0, r1, r2], s_out, 3, 3, vec![1, 1, 1]));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = strip_trailing_end(&got.lock().unwrap());
        let expect: [u128; 6] = [0, 3, 1, 4, 2, 5];
        assert_eq!(v.len(), expect.len());
        for (i, &e) in expect.iter().enumerate() {
            assert_eq!(tile_data(&v[i]), e, "data mismatch at output index {i}");
        }
    }

    /// Lane 0 has a single tile whose `st` never reaches `rank`; lane 1 has a longer group that
    /// does. Lane 0's own `Message::End` must still force a hand-off to lane 1 (not a deadlock),
    /// and the node must not re-peek lane 0 after it closes.
    #[test]
    fn step_deparallelize_end_forces_handoff_even_below_rank() {
        let mut pb = ProgramBuilder::default();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile_msg(100, 0)]),
            s0,
        ));
        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile_msg(200, 0), tile_msg(201, 0), tile_msg(202, 5)]),
            s1,
        ));

        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        pb.add_child(StepDeparallelize::new(vec![r0, r1], s_out, 2, 2, vec![1, 1]));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = strip_trailing_end(&got.lock().unwrap());
        let expect: [u128; 4] = [100, 200, 201, 202];
        assert_eq!(v.len(), expect.len());
        for (i, &e) in expect.iter().enumerate() {
            assert_eq!(tile_data(&v[i]), e, "data mismatch at output index {i}");
        }
    }

    /// `switch_cycles == [2, 1]`: lane 0 holds for two `st >= rank` groups before handing off to
    /// lane 1, which holds for only one before handing back — the N:1 merge counterpart of
    /// `step_parallelize_holds_lane_for_switch_cycles_groups`.
    #[test]
    fn step_deparallelize_holds_lane_for_switch_cycles_groups() {
        let mut pb = ProgramBuilder::default();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        let rank = 2u8;
        // Lane 0 supplies two groups (0,1) and (2,3); lane 1 supplies one group (4,5).
        pb.add_child(GeneratorContext::new(
            move || {
                data_then_end(vec![
                    tile_msg(0, 0),
                    tile_msg(1, 2),
                    tile_msg(2, 0),
                    tile_msg(3, 2),
                ])
            },
            s0,
        ));
        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile_msg(4, 0), tile_msg(5, 2)]),
            s1,
        ));

        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        pb.add_child(StepDeparallelize::new(vec![r0, r1], s_out, 2, rank, vec![2, 1]));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = strip_trailing_end(&got.lock().unwrap());
        let expect: [u128; 6] = [0, 1, 2, 3, 4, 5];
        assert_eq!(v.len(), expect.len());
        for (i, &e) in expect.iter().enumerate() {
            assert_eq!(tile_data(&v[i]), e, "data mismatch at output index {i}");
        }
    }

    /// `st` is clipped to `min(st, rank)` on every tile, on every lane — including the last tile
    /// of the last lane, which is clipped like any other rather than promoted past `rank`.
    #[test]
    fn step_deparallelize_clips_st_to_rank_on_every_tile() {
        let mut pb = ProgramBuilder::default();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        let rank = 2u8;
        // Lane 0 (not the last lane): one group, closing tile's st (5) is clipped to rank.
        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile_msg(100, 0), tile_msg(101, 5)]),
            s0,
        ));
        // Lane 1 (the last lane): two groups, both closing tiles (st=5, st=7) clipped to rank —
        // including the second one, even though it's the last tile of the whole stream.
        pb.add_child(GeneratorContext::new(
            move || {
                data_then_end(vec![
                    tile_msg(10, 0),
                    tile_msg(11, 5),
                    tile_msg(12, 0),
                    tile_msg(13, 7),
                ])
            },
            s1,
        ));

        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        pb.add_child(StepDeparallelize::new(vec![r0, r1], s_out, 2, rank, vec![1, 1]));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = strip_trailing_end(&got.lock().unwrap());
        let expect_data: [u128; 6] = [100, 101, 10, 11, 12, 13];
        let expect_st: [u8; 6] = [0, 2, 0, 2, 0, 2];
        assert_eq!(v.len(), expect_data.len());
        for (i, (&d, &st)) in expect_data.iter().zip(expect_st.iter()).enumerate() {
            assert_eq!(tile_data(&v[i]), d, "data mismatch at output index {i}");
            assert_eq!(tile_st(&v[i]), st, "st mismatch at output index {i}");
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
}

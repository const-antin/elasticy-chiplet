//! [`Serialize`] — merge `parallel_factor` input streams into one **round-robin** output stream:
//! each step locksteps one message from every input (same “row”), then enqueues them in order
//! `input[0]`, `input[1]`, …, `input[parallel_factor − 1]`.
//!
//! **Stop rank:** for every message taken from input index `k`, if `k` is **not** the last input
//! (`k < parallel_factor − 1`), the emitted message has **`st = 0`**. From the **last** input only,
//! **`st` is copied** from the incoming `Tile` / `Ref`. Payload (`Tile::data`, etc.) is unchanged.

use dam::{
    channel::PeekResult,
    context::Context,
    dam_macros::context_macro,
    structures::{ContextInfo, Time},
};

use crate::hwsim::hwsim_df::{
    data::Message,
    operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
};

#[context_macro]
pub struct Serialize {
    data_inputs: Vec<dam::channel::Receiver<Message>>,
    output: dam::channel::Sender<Message>,
    parallel_factor: usize,
}

impl Serialize {
    pub fn new(
        data_inputs: Vec<dam::channel::Receiver<Message>>,
        output: dam::channel::Sender<Message>,
        parallel_factor: usize,
    ) -> Self {
        assert!(
            parallel_factor >= 2,
            "Serialize: parallel_factor must be >= 2, got {parallel_factor}"
        );
        assert_eq!(
            data_inputs.len(),
            parallel_factor,
            "Serialize: data_inputs.len() must equal parallel_factor"
        );
        let s = Self {
            data_inputs,
            output,
            parallel_factor,
            context_info: ContextInfo::default(),
        };
        s.data_inputs.iter().for_each(|r| r.attach_receiver(&s));
        s.output.attach_sender(&s);
        s
    }
}

#[inline]
fn message_st(msg: &Message) -> Option<u8> {
    match msg {
        Message::Tile(t) => Some(t.st),
        Message::Ref(r) => Some(r.st),
        Message::End => None,
    }
}

fn with_stop_rank(msg: Message, st: u8) -> Message {
    match msg {
        Message::Tile(mut t) => {
            t.st = st;
            Message::Tile(t)
        }
        Message::Ref(mut r) => {
            r.st = st;
            Message::Ref(r)
        }
        Message::End => Message::End,
    }
}

impl Context for Serialize {
    fn init(&mut self) {}

    fn run(&mut self) {
        let pf = self.parallel_factor;
        let last_in = pf - 1;
        'outer: loop {
            let mut max_t: Option<Time> = None;
            let mut end_count: usize = 0;
            for k in 0..pf {
                match self.data_inputs[k].dequeue(&self.time) {
                    Ok(mut e) => {
                        max_t = Some(match max_t {
                            None => e.time,
                            Some(m) => m.max(e.time),
                        });
                        if matches!(e.data, Message::End) {
                            end_count += 1;
                            continue;
                        }
                        if (k == last_in) {
                            enqueue_now(&self.time, &self.output, with_stop_rank(e.data, message_st(&e.data).expect("Serialize: Tile/Ref must carry stop rank")));
                        } else {
                            let e = match &mut e.data {
                                Message::Tile(t) => {t.st = 0; Message::Tile(*t)},
                                Message::Ref(r) => {r.st = 0; Message::Ref(*r)},
                                _ => e.data,
                            };
                            enqueue_now(&self.time, &self.output, e);
                        }
                    }
                    Err(_) => {
                        panic!("Serialize: input lane {} closed without Message::End", k);
                    }
                }
            }
            if end_count == pf {
                enqueue_now(&self.time, &self.output, Message::End);
                return;
            }
            if end_count != 0 {
                panic!(
                    "Serialize: {} of {} input lanes delivered End in the same row \
                     (per-row alignment violation)",
                    end_count, pf
                );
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

    use crate::hwsim::hwsim_df::data::{Tile, TaggedTile};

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

    fn tile_st(m: &Message) -> u8 {
        match m {
            Message::Tile(t) => t.st,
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

    /// Input 0 then 1 per row: first slot always `st=0`, second copies source `st`.
    #[test]
    fn serialize_two_streams_mixed_stops() {
        let mut pb = ProgramBuilder::default();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile_msg(1, 1), tile_msg(1, 2)]),
            s0,
        ));
        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile_msg(1, 2), tile_msg(1, 2)]),
            s1,
        ));

        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        pb.add_child(Serialize::new(vec![r0, r1], s_out, 2));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = strip_trailing_end(&got.lock().unwrap());
        assert_eq!(v.len(), 4);
        assert_eq!(tile_st(&v[0]), 0);
        assert_eq!(tile_st(&v[1]), 2);
        assert_eq!(tile_st(&v[2]), 0);
        assert_eq!(tile_st(&v[3]), 2);
    }

    /// Two identical streams; merged `st` pattern is `0, copy, 0, copy, …`.
    #[test]
    fn serialize_two_streams_aligned_ranks() {
        let mut pb = ProgramBuilder::default();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        let row = vec![
            tile_msg(1, 0),
            tile_msg(1, 1),
            tile_msg(1, 0),
            tile_msg(1, 2),
        ];
        pb.add_child(GeneratorContext::new(
            {
                let row = row.clone();
                move || data_then_end(row.clone())
            },
            s0,
        ));
        pb.add_child(GeneratorContext::new(
            move || data_then_end(row.clone()),
            s1,
        ));

        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        pb.add_child(Serialize::new(vec![r0, r1], s_out, 2));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = strip_trailing_end(&got.lock().unwrap());
        assert_eq!(v.len(), 8);
        let expect = [0u8, 0, 0, 1, 0, 0, 0, 2];
        for (i, &e) in expect.iter().enumerate() {
            assert_eq!(tile_st(&v[i]), e, "st mismatch at output index {i}");
        }
    }
}

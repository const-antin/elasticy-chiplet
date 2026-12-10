#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
//! Two inputs (`data`, `ctr`), consumed pairwise like `BinaryMap`: keeps or
//! drops each `data` tile based on a caller-supplied [`CounterPredicate`]
//! evaluated against `ctr`'s real per-element value (`ctr.tile.data` cast to
//! `usize`) — not any value carried by `data` itself, and not an internally
//! tracked count. For a `Scan` loop, two `Filter`s — one on the `prior`
//! stream, one on `next` — both consume the *same* (broadcast) `ctr` stream
//! and share the exact same predicate/config; see `visit_scan` in
//! `downtiler.rs`.
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::hwsim_df::{
    data::{Message, Ref, TaggedTile, Tile},
    operators::{helpers::{advance_on_nothing, enqueue_now, wait_until}, types::CounterPredicate},
};

#[context_macro]
pub struct Filter {
    keep: CounterPredicate,
    data: Receiver<Message>,
    ctr: Receiver<Message>,
    output: Sender<Message>,
}

impl Filter {
    pub fn new(
        keep: CounterPredicate,
        data: Receiver<Message>,
        ctr: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            keep,
            data,
            ctr,
            output,
            context_info: ContextInfo::default(),
        };
        s.data.attach_receiver(&s);
        s.ctr.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for Filter {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match (self.data.peek(), self.ctr.peek()) {
                (PeekResult::Closed, _) | (_, PeekResult::Closed) => {
                    panic!("Filter: input channel closed without Message::End");
                }
                (PeekResult::Nothing(td), _) => advance_on_nothing(&self.time, td),
                (_, PeekResult::Nothing(tc)) => advance_on_nothing(&self.time, tc),
                (PeekResult::Something(ed), PeekResult::Something(ec)) => {
                    wait_until(&self.time, ed.time.max(ec.time));
                    let d = self.data.dequeue(&self.time).unwrap().data;
                    let c = self.ctr.dequeue(&self.time).unwrap().data;
                    match (d, c) {
                        (Message::End, Message::End) => {
                            enqueue_now(&self.time, &self.output, Message::End);
                            self.time.incr_cycles(1);
                            return;
                        }
                        (Message::End, _) | (_, Message::End) => {
                            panic!("Filter: data and ctr streams desynchronised at End");
                        }
                        (Message::Tile(dt), Message::Tile(ct)) => {
                            if (self.keep)(ct.tile.data as usize) {
                                enqueue_now(&self.time, &self.output, Message::Tile(dt));
                            }
                            self.time.incr_cycles(1);
                        }
                        _ => panic!("Filter: expected Tile on both data and ctr"),
                    }
                }
            }
        }
    }
}

/// The `Scan`-loop predicate: keeps a tile iff, for its paired `ctr` value,
/// `(!inclusive && ctr > 0) || (inclusive && ctr < tc - 1)` — the same
/// formula/config on every `Filter` in a lowering regardless of which
/// stream it's attached to, so both streams end up length `tc - 1` either
/// way.
pub fn scan_tuple_predicate(inclusive: bool, tc: usize) -> CounterPredicate {
    Box::new(move |ctr: usize| {
        if inclusive {
            ctr < tc.saturating_sub(1)
        } else {
            ctr > 0
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use dam::simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions};
    use dam::utility_contexts::GeneratorContext;

    fn tile_msg(data: u128) -> Message {
        Message::Tile(TaggedTile {
            tile: Tile { data , ..Default::default() },
            st: 0,
            t_st: 0,
        })
    }

    fn data_then_end(data: Vec<Message>) -> Box<dyn Iterator<Item = Message>> {
        Box::new(data.into_iter().chain(std::iter::once(Message::End)))
    }

    #[dam::dam_macros::context_macro]
    struct Collector {
        input: Receiver<Message>,
        collected: std::sync::Arc<std::sync::Mutex<Vec<Message>>>,
    }

    impl Collector {
        fn new(input: Receiver<Message>, collected: std::sync::Arc<std::sync::Mutex<Vec<Message>>>) -> Self {
            let s = Self {
                input,
                collected,
                context_info: ContextInfo::default(),
            };
            s.input.attach_receiver(&s);
            s
        }
    }

    impl Context for Collector {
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

    /// `data` values are arbitrary payloads; `ctr` carries the real
    /// per-element index (`0..data.len()`) the predicate is evaluated
    /// against.
    fn run_filter(keep: CounterPredicate, data: Vec<u128>) -> Vec<Message> {
        let mut pb = ProgramBuilder::default();
        let (s_data, r_data) = pb.unbounded();
        let (s_ctr, r_ctr) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        let n = data.len() as u128;
        pb.add_child(GeneratorContext::new(
            move || data_then_end(data.iter().map(|&d| tile_msg(d)).collect()),
            s_data,
        ));
        pb.add_child(GeneratorContext::new(
            move || data_then_end((0..n).map(tile_msg).collect()),
            s_ctr,
        ));

        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        pb.add_child(Filter::new(keep, r_data, r_ctr, s_out));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let result = got.lock().unwrap().clone();
        result
    }

    fn tile_data(v: &[Message]) -> Vec<u128> {
        v.iter()
            .filter_map(|m| match m {
                Message::Tile(t) => Some(t.tile.data),
                _ => None,
            })
            .collect()
    }

    /// `tc=4`, exclusive (`inclusive=false`): drops `ctr=0`, keeps the rest —
    /// length `tc - 1 = 3` regardless of mode (see the inclusive case below).
    #[test]
    fn scan_predicate_exclusive_drops_first() {
        let v = run_filter(scan_tuple_predicate(false, 4), vec![10, 11, 12, 13]);
        assert!(matches!(v.last(), Some(Message::End)));
        assert_eq!(tile_data(&v), vec![11, 12, 13]);
    }

    /// `tc=4`, inclusive (`inclusive=true`): drops `ctr=tc-1=3`, keeps the
    /// rest — same length (3) as the exclusive case, just dropping the other
    /// boundary element.
    #[test]
    fn scan_predicate_inclusive_drops_last() {
        let v = run_filter(scan_tuple_predicate(true, 4), vec![10, 11, 12, 13]);
        assert!(matches!(v.last(), Some(Message::End)));
        assert_eq!(tile_data(&v), vec![10, 11, 12]);
    }

    /// Same `(inclusive, tc)` config applied to two independent streams
    /// (standing in for the `prior`/`next` ports) gives equal-length output
    /// either way — the core "same length regardless of mode" property.
    #[test]
    fn scan_predicate_same_config_gives_equal_length_on_both_ports() {
        let prior = run_filter(scan_tuple_predicate(true, 5), vec![1, 2, 3, 4, 5]);
        let next = run_filter(scan_tuple_predicate(true, 5), vec![11, 12, 13, 14, 15]);
        assert_eq!(tile_data(&prior).len(), tile_data(&next).len());
        assert_eq!(tile_data(&prior).len(), 4);
    }
}

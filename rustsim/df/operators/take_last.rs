#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
//! Keeps the last logical tile of each sub-stream, discarding the rest.
//! The natural complement to a `Scan`'s own end-token design (see
//! `nodes::TakeLast`'s doc comment): rather than a new reduction primitive
//! duplicating `Scan`'s two-operand fold (`fn1`/`fn2`) just to get a
//! single final value, this taps a `Scan`'s already-computed output and
//! keeps only the tiles the loop itself already knows are final.
//!
//! "Last" is decided per tile from `t_st` against a static `rank`, the
//! same absolute test every other boundary-detecting operator uses.
//! `t_st` closes LOGICAL tile levels and is unaffected by physical churn
//! (downtiling, scatter, lane merges), so it is constant across all the
//! physical tiles of one logical tile -- which is exactly the set
//! that must survive, since downtiling makes each physical tile an
//! independent loop carry (one control context each).
//!
//! `st` cannot express this. It counts how many innermost physical dims
//! roll over together, so for a downtiled `(1,3,2,2)` Scan output it
//! repeats 0,1,0,2 within every step and the final step's physical tiles read
//! 0,1,0,4 -- the leading three indistinguishable from earlier steps'.
//! An earlier version held one tile and emitted it when its successor
//! arrived with a strictly smaller `st`, which both mis-fired on the
//! interior boundaries of a multi-physical tile payload and could not emit a
//! whole logical tile without holding one tile per context (a `Tile` is
//! 256 bits and `MAX_SCAN_CONTEXTS` is 64).
//!
//! Mirrors `TakeLast.bsv` and rustsim's `Cfg::TakeLast`
//! (`elements/meta.rs`).
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::compiler::df::{
    data::Message,
    operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
};

#[context_macro]
pub struct TakeLast {
    input: Receiver<Message>,
    output: Sender<Message>,
    /// Logical-tile level the scanned axis closes at. Unlike an `st`-space
    /// rank this needs no downtiling correction, because `t_st` excludes
    /// the physical dims downtiling appends. 1 for a Scan tap whose
    /// scanned axis is the innermost logical axis, which is the usual case.
    rank: u8,
}

impl TakeLast {
    pub fn new(input: Receiver<Message>, output: Sender<Message>, rank: u8) -> Self {
        let s = Self {
            input,
            output,
            rank,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for TakeLast {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.input.dequeue(&self.time).unwrap().data;
                    match m {
                        Message::Tile(t) => {
                            if t.t_st >= self.rank {
                                enqueue_now(&self.time, &self.output, Message::Tile(t));
                                self.time.incr_cycles(1);
                            }
                        }
                        Message::End => {
                            enqueue_now(&self.time, &self.output, Message::End);
                            self.time.incr_cycles(1);
                            return;
                        }
                        Message::Ref(_) => panic!("TakeLast: expected Tile or End, got Ref"),
                    }
                }
                PeekResult::Nothing(pt) => advance_on_nothing(&self.time, pt),
                PeekResult::Closed => panic!("TakeLast: input channel closed without Message::End"),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::df::data::{Tile, TaggedTile};
    use dam::simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions};
    use dam::utility_contexts::GeneratorContext;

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
            let s = Self { input, collected, context_info: ContextInfo::default() };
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

    /// A flat single-invocation stream of single-tile steps, e.g. a Scan tap
    /// with `out_shape (n,1,1)`: no logical level closes until the very last
    /// step, so `t_st` is 0 throughout and 1 on the final tile.
    fn flat(data: Vec<u128>) -> Vec<(u128, u8, u8)> {
        let n = data.len();
        data.into_iter()
            .enumerate()
            .map(|(i, d)| (d, 2, if i + 1 == n { 1 } else { 0 }))
            .collect()
    }

    fn tiles_of(v: &[Message]) -> Vec<u128> {
        v.iter()
            .filter_map(|m| match m {
                Message::Tile(t) => Some(t.tile.data),
                _ => None,
            })
            .collect()
    }

    #[test]
    fn keeps_only_the_final_real_tile() {
        let v = run_take_last_full(flat(vec![10, 11, 12, 13]), 1);
        assert_eq!(v.len(), 2, "expected exactly [last tile, End], got {v:?}");
        assert_eq!(tiles_of(&v), vec![13]);
        assert!(matches!(v[1], Message::End));
    }

    #[test]
    fn singleton_stream_forwards_its_one_tile() {
        let v = run_take_last_full(flat(vec![42]), 1);
        assert_eq!(v.len(), 2);
        assert_eq!(tiles_of(&v), vec![42]);
        assert!(matches!(v[1], Message::End));
    }

    #[test]
    fn empty_stream_forwards_only_end() {
        let v = run_take_last_full(vec![], 1);
        assert_eq!(v.len(), 1, "expected just [End], got {v:?}");
        assert!(matches!(v[0], Message::End));
    }

    /// A 3-invocation Scan fold output (4 single-tile steps each), the
    /// multi-invocation decode-layer shape: each invocation's final step
    /// closes a logical level (`t_st` 1) and the global end closes one
    /// deeper (`t_st` 2), so one tile per invocation comes out. `st` is
    /// deliberately uniform here to show the verdict no longer depends on it.
    #[test]
    fn keeps_the_final_tile_of_each_invocation() {
        let v = run_take_last_full(
            vec![
                (10, 2, 0), (11, 2, 0), (12, 2, 0), (13, 2, 1),
                (20, 2, 0), (21, 2, 0), (22, 2, 0), (23, 2, 1),
                (30, 2, 0), (31, 2, 0), (32, 2, 0), (33, 2, 2),
            ],
            1,
        );
        assert_eq!(tiles_of(&v), vec![13, 23, 33], "one tile per invocation, got {v:?}");
        assert!(matches!(v.last(), Some(Message::End)));
    }

    /// A rank above every `t_st` in the stream keeps nothing: the level the
    /// scanned axis was supposed to close never does. Guards against a
    /// silently-wrong rank looking like correct behaviour.
    #[test]
    fn rank_deeper_than_the_stream_keeps_nothing() {
        let v = run_take_last_full(flat(vec![10, 11, 12, 13]), 3);
        assert_eq!(tiles_of(&v), Vec::<u128>::new(), "got {v:?}");
        assert!(matches!(v.last(), Some(Message::End)));
    }

    fn run_take_last_full(data: Vec<(u128, u8, u8)>, rank: u8) -> Vec<Message> {
        let mut pb = ProgramBuilder::default();
        let (s_in, r_in) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        pb.add_child(GeneratorContext::new(
            move || {
                data_then_end(
                    data.iter()
                        .map(|&(d, st, t_st)| {
                            Message::Tile(TaggedTile { tile: Tile { data: d , ..Default::default() }, st, t_st })
                        })
                        .collect(),
                )
            },
            s_in,
        ));
        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        pb.add_child(TakeLast::new(r_in, s_out, rank));

        let initialized = pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap();
        let _ = initialized.run(RunOptions::default());
        let result = got.lock().unwrap().clone();
        result
    }

    /// A downtiled multi-context Scan output: `out_shape (1,3,2,2)`, so each
    /// of the 3 steps carries a 2x2 logical tile as 4 interleaved physical
    /// physical tiles, one per control context. `st` counts physical dim
    /// rollovers, so it repeats 0,1,0,2 within every step; `t_st` closes
    /// logical levels only and is therefore CONSTANT across a step's four
    /// physical tiles, 0 for the first two steps and 2 for the last.
    ///
    /// The whole final logical tile must come out -- all four physical tiles,
    /// since each is an independent loop carry. Judging by `st` cannot do
    /// this: the last step's physical tiles carry 0,1,0,4 and the leading three
    /// are indistinguishable from earlier steps'.
    #[test]
    fn keeps_every_physical_tile_of_the_final_logical_tile() {
        let v = run_take_last_full(
            vec![
                (10, 0, 0), (11, 1, 0), (12, 0, 0), (13, 2, 0),
                (20, 0, 0), (21, 1, 0), (22, 0, 0), (23, 2, 0),
                (30, 0, 2), (31, 1, 2), (32, 0, 2), (33, 4, 2),
            ],
            1,
        );
        assert_eq!(
            tiles_of(&v),
            vec![30, 31, 32, 33],
            "expected the final logical tile's 4 physical tiles, got {v:?}"
        );
        assert!(matches!(v.last(), Some(Message::End)));
    }

    /// The `st` values in the multi-context stream above are actively
    /// misleading -- the old lookahead read them as six invocation closes
    /// (`11, 13, 21, 23, 31, 33`) and over-fed a writer expecting four,
    /// which is what deadlocked the flash attention `multictx_s4` fixture.
    /// Same stream, same rank, judged on `t_st`: exactly the four that
    /// belong to the final logical tile.
    #[test]
    fn st_drops_inside_a_logical_tile_are_not_boundaries() {
        let v = run_take_last_full(
            vec![
                (10, 0, 0), (11, 1, 0), (12, 0, 0), (13, 2, 0),
                (20, 0, 0), (21, 1, 0), (22, 0, 0), (23, 2, 0),
                (30, 0, 2), (31, 1, 2), (32, 0, 2), (33, 4, 2),
            ],
            1,
        );
        let tiles = tiles_of(&v);
        assert_eq!(tiles.len(), 4, "st-driven over-emission is back: {tiles:?}");
        assert!(
            !tiles.contains(&11) && !tiles.contains(&21),
            "interior physical tiles leaked out: {tiles:?}"
        );
    }
}

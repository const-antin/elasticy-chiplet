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
    operators::{
        helpers::{advance_on_nothing, enqueue_now, wait_until},
        trace::trace_df_error,
    },
};

use crate::hwsim::hwsim_df::operators::types::BinaryTileFn;

#[context_macro]
pub struct BinaryMap {
    f: BinaryTileFn,
    /// When set (e.g. from pre-pack graph), mismatch errors are attributed in `HWSIM_DF_TRACE` JSONL.
    graph_trace_id: Option<u64>,
    /// `None`: both inputs' `st`/`t_st` must agree (checked, then `in0`'s
    /// used) — the original strict synchronized-combine behavior. `Some(0)`
    /// / `Some(1)`: the output's `st`/`t_st` come only from that input, with
    /// no check that the other agrees — for a `Scan` loop's first fold,
    /// where one input is `Select`'s loop-carried state (tokens not
    /// meaningful on their own) and the other is a real streamed operand.
    st_from_input: Option<usize>,
    in0: Receiver<Message>,
    in1: Receiver<Message>,
    output: Sender<Message>,
}

impl BinaryMap {
    pub fn new(
        f: BinaryTileFn,
        graph_trace_id: Option<u64>,
        in0: Receiver<Message>,
        in1: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        Self::new_with_st_from_input(f, graph_trace_id, None, in0, in1, output)
    }

    pub fn new_with_st_from_input(
        f: BinaryTileFn,
        graph_trace_id: Option<u64>,
        st_from_input: Option<usize>,
        in0: Receiver<Message>,
        in1: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            f,
            graph_trace_id,
            st_from_input,
            in0,
            in1,
            output,
            context_info: ContextInfo::default(),
        };
        s.in0.attach_receiver(&s);
        s.in1.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for BinaryMap {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match (self.in0.peek(), self.in1.peek()) {
                (PeekResult::Closed, _) | (_, PeekResult::Closed) => {
                    panic!("BinaryMap: input channel closed without Message::End");
                }
                (PeekResult::Nothing(ta), _) => advance_on_nothing(&self.time, ta),
                (_, PeekResult::Nothing(tb)) => advance_on_nothing(&self.time, tb),
                (PeekResult::Something(ea), PeekResult::Something(eb)) => {
                    let tmax = ea.time.max(eb.time);
                    wait_until(&self.time, tmax);
                    let a = self.in0.dequeue(&self.time).unwrap().data;
                    let b = self.in1.dequeue(&self.time).unwrap().data;
                    let out = match (a, b) {
                        (Message::End, Message::End) => {
                            enqueue_now(&self.time, &self.output, Message::End);
                            self.time.incr_cycles(1);
                            return;
                        }
                        (Message::End, _) | (_, Message::End) => {
                            trace_df_error(
                                self.time.tick().time(),
                                self.graph_trace_id,
                                "binary_map_end_desync",
                                "one input ended before the other",
                            );
                            panic!("BinaryMap: streams desynchronised at End");
                        }
                        (Message::Tile(ta), Message::Tile(tb)) => {
                            // `st` comes from the designated operand, but
                            // `t_st` takes the MAX of both. A Scan fold sets
                            // `st_from_input = 1` because the loop-carried
                            // state's *physical* tokens are meaningless --
                            // but its *logical* token carries the level the
                            // loop itself added (see `Select`), and that must
                            // survive to reach `TakeLast`. Taking the max
                            // keeps the streamed operand's own logical levels
                            // and adds the loop's on top.
                            // HWSIM_DF_ST_FROM_INPUT_STRICT=1 takes `t_st` from
                            // the DESIGNATED operand only, instead of the max.
                            //
                            // Why this is worth a knob: the max is what stops
                            // `TakeLast` from isolating a chunked scan's
                            // per-chunk finals. Measured on the L4 flash-decode
                            // region (C=2, B=2, KV=2, so the correct finals count
                            // is regions*C = 8), tracing one scan chain hop by
                            // hop:
                            //     Select#156     t_st{0:16,1:8,2:6,3:2}  >=2: 8
                            //     Broadcast#157  (unchanged)             >=2: 8
                            //     Map#158 (fold) t_st{0:12,1:10,2:8,3:2} >=2: 10
                            // At the Select the loop's own level marks exactly
                            // the 8 per-chunk finals. The fold's max then folds
                            // the STREAMED operand's logical levels (the [B, KV]
                            // data nesting) into the same field, so `t_st >= 2`
                            // now means "closed two levels of EITHER kind" and
                            // selects 10. `TakeLast` reads t_st, so no rank can
                            // recover the 8: rank 1 gives 20, rank 2 gives 10.
                            // That is why the flash-decode merge's reduction
                            // cannot be made to reduce over chunks at any
                            // `accum_rank`.
                            //
                            // The max is DELIBERATE (see the note above) -- the
                            // `next` stream feeds both the loop-back and the
                            // finals tap, and the streamed operand's levels are
                            // wanted by other consumers. So this is a design
                            // tension, not a typo, and the knob exists to measure
                            // which side actually matters before changing a
                            // default.
                            //
                            // NOTE the struct field's own doc says "the output's
                            // `st`/`t_st` come only from that input", which is
                            // what this knob does -- the doc is STALE relative to
                            // the max, and one of the two must be corrected.
                            //
                            // SCOPE: this is the dfsim operator only. The fabric
                            // uses the BSV `BinaryMap`/`TakeLast`, so a win here
                            // proves the DIAGNOSIS but is not a hardware fix
                            // until the BSV matches.
                            // HWSIM_DF_TST_MODE selects how the two operands'
                            // `t_st` combine when `st_from_input` designates one.
                            // MEASURED on the L4 flash-decode region (C=2, B=2,
                            // KV=2 => regions=4, correct finals = regions*C = 8);
                            // the finals stream must show BOTH a per-chunk level
                            // (so TakeLast can select 8) and a per-region level
                            // (so the merge reduce can break into 4 groups):
                            //
                            //   max    (legacy) finals t_st{0:12,1:10,2:8,3:2}
                            //          -> TakeLast can only get 20 or 10, never 8
                            //   strict (t_st from the designated operand only)
                            //          -> TakeLast gets exactly 8, BUT the finals
                            //             are all t_st=2, a FLAT distribution with
                            //             no region boundary left, so the reduce
                            //             has nothing to break on
                            //
                            // So neither extreme is right: `max` conflates the
                            // loop level with the streamed operand's data nesting
                            // into one number, and `strict` discards the nesting.
                            // The legacy comment's own words are *"adds the loop's
                            // on top"* -- which is an ADD, not a max. `sum` and
                            // `gated` test that reading: the loop's level should
                            // sit INSIDE the operand's outer axes, so a tile that
                            // ends the loop step closes 1 level, and if it also
                            // ends outer axes it closes correspondingly more.
                            let mode = std::env::var("HWSIM_DF_TST_MODE")
                                .unwrap_or_else(|_| "max".to_string());
                            let comb = |state: u8, operand: u8| -> u8 {
                                match mode.as_str() {
                                    "strict" => state,
                                    "sum" => state.saturating_add(operand),
                                    // `gated`: no level closes at all unless the
                                    // loop step itself is last; when it is, the
                                    // loop's level plus every outer axis that
                                    // closes with it.
                                    "gated" => {
                                        if state == 0 { 0 } else { state.saturating_add(operand) }
                                    }
                                    _ => state.max(operand),
                                }
                            };
                            let (st, t_st) = match self.st_from_input {
                                // in0 is the loop-carried state, in1 the streamed
                                // operand (a Scan fold designates input 1).
                                //
                                // Some(0) is STRICT (no comb): that mode means
                                // "pair a foreign-structured side stream into
                                // this one" (the ragged-mask apply zips), and
                                // the side stream's own closures must not leak
                                // into the output. The BSV BinaryMap was given
                                // the same asymmetry after the mask stream's
                                // cache-walk request close (st=4, t_st=2)
                                // leaked into the scores via max() and wedged
                                // the scan ring at ~4/256 invocations in every
                                // mask variant. HWSIM_DF_TST_MODE only governs
                                // the Scan-fold arm below.
                                Some(0) => (ta.st, ta.t_st),
                                Some(1) => (tb.st, comb(ta.t_st, tb.t_st)),
                                Some(other) => panic!(
                                    "BinaryMap: st_from_input index {other} out of range (only 0/1)"
                                ),
                                None => {
                                    if ta.st != tb.st {
                                        trace_df_error(
                                            self.time.tick().time(),
                                            self.graph_trace_id,
                                            "binary_map_tile_meta_mismatch",
                                            &format!(
                                                "st {} vs {}",
                                                ta.st, tb.st
                                            ),
                                        );
                                    }
                                    assert_eq!(ta.st, tb.st, "BinaryMap: inputs have different stop tokens (graph node {:?})", self.graph_trace_id);
                                    (ta.st, ta.t_st)
                                }
                            };
                            Message::Tile(TaggedTile {
                                tile: (self.f)(ta.tile, tb.tile),
                                st,
                                t_st,
                            })
                        }
                        (a, _) => a,
                    };
                    enqueue_now(&self.time, &self.output, out);
                    self.time.incr_cycles(1);
                }
            }
        }
    }
}

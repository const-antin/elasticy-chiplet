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

/// Expands sequence-length scalars into 2-bit encoded routing tokens.
///
/// For each input scalar value n:
/// - Emits n outputs total
/// - First n-1 outputs: 2'b10 (non-last marker, encoded as 2)
/// - Last output (nth): 2'b01 (last marker, encoded as 1)
///
/// The 2-bit value is encoded in the lower 2 bits of `Tile.data`.
#[context_macro]
pub struct FilterLastTile {
    input: Receiver<Message>,
    output: Sender<Message>,
    /// Number of tokens to emit for current scalar
    num_tokens: u64,
    /// Current emission index (0 to num_tokens-1)
    emit_idx: u64,
    /// Whether we're currently emitting tokens
    held: bool,
    /// The stop token from the input
    trigger_st: u8,
    /// The t_st from the input
    trigger_t_st: u8,
}

impl FilterLastTile {
    pub fn new(input: Receiver<Message>, output: Sender<Message>) -> Self {
        let s = Self {
            input,
            output,
            num_tokens: 0,
            emit_idx: 0,
            trigger_st: 0,
            trigger_t_st: 0,
            held: false,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for FilterLastTile {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            // If not currently emitting tokens, read next scalar
            if !self.held {
                match self.input.peek() {
                    PeekResult::Something(el) => {
                        wait_until(&self.time, el.time);
                        let m = self.input.dequeue(&self.time).unwrap().data;
                        if matches!(m, Message::End) {
                            enqueue_now(&self.time, &self.output, Message::End);
                            self.time.incr_cycles(1);
                            return;
                        }
                        // Extract scalar value from Tile
                        match m {
                            Message::Tile(t) => {
                                self.num_tokens = t.tile.data as u64;
                                self.emit_idx = 0;
                                self.held = true;
                                self.trigger_st = t.st;
                                self.trigger_t_st = t.t_st;
                            }
                            _ => {
                                // Non-Tile messages pass through as-is
                                enqueue_now(&self.time, &self.output, m);
                            }
                        }
                        self.time.incr_cycles(1);
                    }
                    PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                    PeekResult::Closed => {
                        panic!("FilterLastTile: input channel closed without Message::End");
                    }
                }
            }

            // Emit tokens for current scalar
            if self.held {
                if self.emit_idx < self.num_tokens {
                    // let is_before_last = self.emit_idx + 2 >= self.num_tokens;
                    let is_before_last = false;
                    let is_last = self.emit_idx + 1 >= self.num_tokens;
                    let encoded_value = if is_last { 1u128 } else { 2u128 };
                    let out = Message::Tile(TaggedTile {
                        tile: Tile {
                            data: encoded_value,
                         ..Default::default() },
                        st: if is_before_last || is_last { self.trigger_st + 1} else { 2 },
                        t_st: if is_before_last || is_last { self.trigger_t_st + 1 } else { 2 },
                    });
                    enqueue_now(&self.time, &self.output, out);
                    self.emit_idx += 1;
                    self.time.incr_cycles(1);
                } else {
                    // Finished emitting all tokens for this scalar
                    self.held = false;
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use std::{println, sync::{Arc, Mutex}};

    use dam::{simulation::{ProgramBuilder, RunOptions}, utility_contexts::GeneratorContext};

    use super::*;

    use crate::hwsim::hwsim_df::test_utils::test_utils::*;


    #[test]
    fn test_filter_last_tile_expansion() {
        // Test the expansion logic for scalar value 3
        // Should emit: [2, 2, 1] (2'b10, 2'b10, 2'b01)

        let shape_in = [2, 1, 4];
        let values_in = [6, 8, 12, 14, 10, 4, 2, 8];

        let input_msgs = gen_stream_v(&shape_in, &values_in);

        let mut pb = ProgramBuilder::default();
        let (s_data, r_data) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();

        pb.add_child(GeneratorContext::new(
            move || Box::new(data_then_end(input_msgs).into_iter()),
            s_data,
        ));

        let results: Arc<Mutex<Vec<Message>>> = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));

        pb.add_child(FilterLastTile::new(
            r_data,
            s_out,
        ));

        let results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, results.clone()));

        let executed = pb
            .initialize(Default::default())
            .unwrap()
            .run(RunOptions::default());
        executed.elapsed_cycles();

        let res = results.lock().unwrap();
        let got = extract_tiles_with_st(&res);

        println!("Got: {:?}", got);
    }
}

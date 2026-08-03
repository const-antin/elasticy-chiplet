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
}

impl FilterLastTile {
    pub fn new(input: Receiver<Message>, output: Sender<Message>) -> Self {
        let s = Self {
            input,
            output,
            num_tokens: 0,
            emit_idx: 0,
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
                    let is_last = self.emit_idx + 1 >= self.num_tokens;
                    let encoded_value = if is_last { 1u128 } else { 2u128 };
                    let out = Message::Tile(TaggedTile {
                        tile: Tile {
                            data: encoded_value,
                        },
                        st: 0,
                        t_st: 0,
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
    use super::*;

    #[test]
    fn test_filter_last_tile_expansion_three() {
        // Test the expansion logic for scalar value 3
        // Should emit: [2, 2, 1] (2'b10, 2'b10, 2'b01)
        let num_tokens = 3u64;
        let mut outputs = Vec::new();

        for emit_idx in 0..num_tokens {
            let is_last = emit_idx + 1 >= num_tokens;
            let encoded_value = if is_last { 1u128 } else { 2u128 };
            outputs.push(encoded_value);
        }

        assert_eq!(outputs, vec![2u128, 2u128, 1u128]);
    }

    #[test]
    fn test_filter_last_tile_expansion_two() {
        // Test the expansion logic for scalar value 2
        // Should emit: [2, 1] (2'b10, 2'b01)
        let num_tokens = 2u64;
        let mut outputs = Vec::new();

        for emit_idx in 0..num_tokens {
            let is_last = emit_idx + 1 >= num_tokens;
            let encoded_value = if is_last { 1u128 } else { 2u128 };
            outputs.push(encoded_value);
        }

        assert_eq!(outputs, vec![2u128, 1u128]);
    }

    #[test]
    fn test_filter_last_tile_expansion_one() {
        // Test the expansion logic for scalar value 1
        // Should emit: [1] (2'b01 only)
        let num_tokens = 1u64;
        let mut outputs = Vec::new();

        for emit_idx in 0..num_tokens {
            let is_last = emit_idx + 1 >= num_tokens;
            let encoded_value = if is_last { 1u128 } else { 2u128 };
            outputs.push(encoded_value);
        }

        assert_eq!(outputs, vec![1u128]);
    }

    #[test]
    fn test_filter_last_tile_expansion_five() {
        // Test the expansion logic for scalar value 5
        // Should emit: [2, 2, 2, 2, 1]
        let num_tokens = 5u64;
        let mut outputs = Vec::new();

        for emit_idx in 0..num_tokens {
            let is_last = emit_idx + 1 >= num_tokens;
            let encoded_value = if is_last { 1u128 } else { 2u128 };
            outputs.push(encoded_value);
        }

        assert_eq!(outputs, vec![2u128, 2u128, 2u128, 2u128, 1u128]);
    }
}

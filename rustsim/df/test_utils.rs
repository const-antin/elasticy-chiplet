pub mod test_utils {
    use dam::{channel::{Receiver, Sender}, simulation::ProgramBuilder, structures::ContextInfo, utility_contexts::GeneratorContext};

use crate::hwsim::hwsim_df::data::{Message, TaggedTile, Tile};

    
    pub fn tile_msg(val: u128, st: u8, t_st: u8, _end: bool) -> Message {
        Message::Tile(TaggedTile {
            tile: Tile { data: val , ..Default::default() },
            st,
            t_st,
        })
    }

    /// Append a trailing `Message::End` to a sequence of data messages.
    pub fn data_then_end(mut data: Vec<Message>) -> Vec<Message> {
        data.push(Message::End);
        data
    }

    /// Strip a single trailing `Message::End` from a collected stream so
    /// existing data-only assertions keep working under the new contract.
    pub fn strip_trailing_end(mut msgs: Vec<Message>) -> Vec<Message> {
        if matches!(msgs.last(), Some(Message::End)) {
            msgs.pop();
        }
        msgs
    }

    #[dam::dam_macros::context_macro]
    pub struct Collector {
        input: Receiver<Message>,
        collected: std::sync::Arc<std::sync::Mutex<Vec<Message>>>,
    }

    impl Collector {
        pub fn new(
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

    pub fn dead_sender(pb: &mut ProgramBuilder, s: Sender<Message>) {
        pb.add_child(GeneratorContext::new(
            || Box::new(std::iter::empty::<Message>()),
            s,
        ));
    }

    pub fn dead_receiver(pb: &mut ProgramBuilder, r: Receiver<Message>) {
        let sink = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r, sink));
    }

    pub fn extract_tiles(results: &[Message]) -> Vec<u128> {
        results
            .iter()
            .filter_map(|m| match m {
                Message::Tile(t) => Some(t.tile.data),
                _ => None,
            })
            .collect()
    }

    pub fn extract_tiles_with_st(results: &[Message]) -> Vec<(u128, u8)> {
        results
            .iter()
            .filter_map(|m| match m {
                Message::Tile(t) => Some((t.tile.data, t.st)),
                _ => None,
            })
            .collect()
    }

    pub fn extract_st(results: &[Message]) -> Vec<u8> {
        results
            .iter()
            .filter_map(|m| match m {
                Message::Tile(t) => Some(t.st),
                _ => None,
            })
            .collect()
    }

    /// Infer the shape of a tensor from its stop-token (st) sequence.
    /// The st values encode dimension boundaries: st increases when inner dimensions close.
    /// For each st level, compute the stride (distance between occurrences of that st).
    /// Individual dimensions are computed from stride ratios.
    /// Returns shape in order from outermost to innermost dimension.
    pub fn infer_shape_from_st(st_sequence: &[u8]) -> Vec<u32> {
        if st_sequence.is_empty() {
            return vec![];
        }

        let max_st = *st_sequence.iter().max().unwrap_or(&0);
        if max_st == 0 {
            return vec![st_sequence.len() as u32];
        }

        let mut strides: Vec<u32> = vec![];

        // For each st level, find the recurring stride (distance between occurrences)
        for level in 1..=max_st {
            // Find all positions where st >= level
            let positions: Vec<usize> = st_sequence
                .iter()
                .enumerate()
                .filter_map(|(i, &s)| if s >= level { Some(i) } else { None })
                .collect();

            if positions.is_empty() {
                continue;
            }

            // Stride is distance between first two occurrences of this level
            let stride = if positions.len() > 1 {
                (positions[1] - positions[0]) as u32
            } else {
                // Only one occurrence - infer from total length
                st_sequence.len() as u32
            };

            strides.push(stride);
        }

        // Convert cumulative strides to individual dimension sizes
        let mut shape = vec![];
        let mut prev_stride = 1u32;

        for stride in strides {
            let dim_size = stride / prev_stride;
            shape.push(dim_size);
            prev_stride = stride;
        }

        // Add the outermost dimension if needed
        let total_elements = st_sequence.len() as u32;
        let inner_product: u32 = shape.iter().product();
        if inner_product > 0 && inner_product < total_elements {
            let outer_dim = total_elements / inner_product;
            shape.push(outer_dim);
        }

        // Reverse to get shape from outermost to innermost (not closure order)
        shape.reverse();
        shape
    }

    /// Returns the stop value for a given index and shape.
    pub fn stop_of(idx: &[u32], shape: &[u32]) -> u8 {
        let mut st: u8 = 0;
        let mut carry = true;
        let mut seen: u8 = 0;
        for d in (0..shape.len()).rev() {
            seen += 1;
            let end_d = idx[d] + 1 == shape[d];
            if carry && end_d {
                st = seen;
            }
            carry &= end_d;
        }
        st
    }

    pub fn bump(idx: &mut [u32], shape: &[u32]) {
        for d in (0..shape.len()).rev() {
            if idx[d] + 1 < shape[d] {
                idx[d] += 1;
                return;
            }
            idx[d] = 0;
        }
    }

    pub fn gen_stream(shape: &[u32]) -> Vec<Message> {
        let total: u32 = shape.iter().product();
        let mut input_msgs: Vec<Message> = Vec::with_capacity(total as usize);
        let mut idx = vec![0u32; shape.len()];
        for i in 0..total {
            let st = stop_of(&idx, shape);
            let end = i + 1 == total;
            input_msgs.push(tile_msg(i as u128, st, 0, end));
            bump(&mut idx, shape);
        }
        input_msgs
    }

    pub fn gen_stream_v(shape: &[u32], values: &[u128]) -> Vec<Message> {
        let total: u32 = shape.iter().product();
        assert_eq!(total as usize, values.len());
        let mut input_msgs: Vec<Message> = Vec::with_capacity(total as usize);
        let mut idx = vec![0u32; shape.len()];
        for i in 0..total {
            let st = stop_of(&idx, shape);
            let end = i + 1 == total;
            input_msgs.push(tile_msg(values[i as usize], st, 0, end));
            bump(&mut idx, shape);
        }
        input_msgs
    }
}
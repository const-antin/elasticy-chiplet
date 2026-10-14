//! [`Parallelize`] — each tile goes to one output (`i % parallel_factor`). **`t_st`** is forwarded
//! unchanged. **`st`** on the output is a small tag derived from odometer indices over a
//! row-major **R×C** logical tile grid (`logical_tile_size = [R, C]`):
//!
//! - **`i`** — column index within the current row (`0..C`)
//! - **`j`** — row index (`0..R`)
//!
//! ```text
//! output_st = 0
//! if i + parallel_factor >= C:
//!     output_st = 1
//!     if j + 1 == R:
//!         output_st = t_st + 2   (input tile t_st)
//! j = (j + (1 if i + 1 == C else 0)) % R
//! i = (i + 1) % C
//! ```
//!
//! Comparison is **`>=`** so the boundary `i + parallel_factor == C` is included (with strict
//! `>`, almost no steps would see `output_st = 1` for typical `C`, `pf`).
//! State between cycles is **`i`** and **`j`**.

use dam::{
    channel::PeekResult,
    context::Context,
    dam_macros::context_macro,
    structures::{ContextInfo, TimeManager},
};

use crate::hwsim::hwsim_df::{
    data::{Message, Ref, TaggedTile, Tile},
    operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
};

fn send_msg(
    time: &TimeManager,
    sender: &dam::channel::Sender<Message>,
    offset: u8,
    orig_t_st: u8,
    data: Message,
) {
    let msg = match data {
        Message::Tile(t) => Message::Tile(TaggedTile {
            tile: Tile { data: t.tile.data , ..Default::default() },
            st: offset,
            t_st: orig_t_st,
        }),
        Message::Ref(r) => Message::Ref(Ref {
            id: r.id,
            st: offset,
            t_st: orig_t_st,
            stop: r.stop,
            dealloc: r.dealloc,
        }),
        Message::End => Message::End,
    };
    enqueue_now(time, sender, msg);
}

#[context_macro]
pub struct Parallelize {
    data_input: dam::channel::Receiver<Message>,
    outputs: Vec<dam::channel::Sender<Message>>,
    parallel_factor: usize,
    /// Logical tile grid `[rows, cols]` for the odometer (not micro-tile element counts).
    logical_tile_size: [usize; 2],
    /// Column index within the current row (`0..logical_tile_size[1]`).
    i: usize,
    /// Row index (`0..logical_tile_size[0]`).
    j: usize,
}

impl Parallelize {
    pub fn new(
        data_input: dam::channel::Receiver<Message>,
        outputs: Vec<dam::channel::Sender<Message>>,
        parallel_factor: usize,
        logical_tile_size: [usize; 2],
    ) -> Self {
        assert!(parallel_factor >= 2, "Parallelize: parallel_factor must be >= 2");
        assert_eq!(
            outputs.len(),
            parallel_factor,
            "Parallelize: outputs.len() must equal parallel_factor"
        );
        assert!(
            logical_tile_size[0] >= 1 && logical_tile_size[1] >= 1,
            "Parallelize: logical_tile_size [rows, cols] must both be >= 1, got {:?}",
            logical_tile_size
        );
        let s = Self {
            data_input,
            outputs,
            parallel_factor,
            logical_tile_size,
            i: 0,
            j: 0,
            context_info: ContextInfo::default(),
        };
        s.data_input.attach_receiver(&s);
        s.outputs.iter().for_each(|o| o.attach_sender(&s));
        s
    }

    /// Next `(output_st, i', j')` from `(i, j)` and this tile’s input **`t_st`** (column-end tag).
    fn step_odometer(&self, t_st: u8) -> (u128, usize, usize) {
        let rows = self.logical_tile_size[0];
        let cols = self.logical_tile_size[1];
        let pf = self.parallel_factor;
        let i = self.i;
        let j = self.j;

        let mut output_st: u32 = 0;
        if i + pf >= cols {
            output_st = 1;
            if j + 1 == rows {
                output_st = u32::from(t_st).saturating_add(2);
            }
        }
        let j_new = (j + usize::from(i + 1 == cols)) % rows;
        let i_new = (i + 1) % cols;
        println!("Parallelize: step_odometer: output_st={output_st}, i_new={i_new}, j_new={j_new}, t_st={t_st}");
        println!("Parallelize: output stop token, data={output_st}");
        (u128::from(output_st), i_new, j_new)
    }

}

impl Context for Parallelize {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            let output = self.i % self.parallel_factor;
            match self.data_input.peek() {
                PeekResult::Closed => {
                    panic!("Parallelize: data_input closed without Message::End");
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Something(el) => {
                    println!("Parallelize: input: {:?}", el.data);
                    wait_until(&self.time, el.time);
                    if matches!(el.data, Message::End) {
                        let _ = self.data_input.dequeue(&self.time).unwrap();
                        for o in &self.outputs {
                            enqueue_now(&self.time, o, Message::End);
                        }
                        self.time.incr_cycles(1);
                        return;
                    }
                    let orig_t_st = match &el.data {
                        Message::Tile(t) => t.t_st,
                        Message::Ref(r) => r.t_st,
                        Message::End => 0,
                    };
                    let (offset, i_new, j_new) = self.step_odometer(orig_t_st);
                    self.i = i_new;
                    self.j = j_new;
                    let m = self.data_input.dequeue(&self.time).unwrap().data;
                    let offset_u8 = u8::try_from(offset).unwrap_or(u8::MAX);
                    send_msg(
                        &self.time,
                        &self.outputs[output],
                        offset_u8,
                        orig_t_st,
                        m,
                    );
                    self.time.incr_cycles(1);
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
    use crate::hwsim::hwsim_df::operators::serialize::Serialize;

    fn pair(st: u8, hi: u8) -> Message {
        Message::Tile(TaggedTile {
            tile: Tile {
                data: u128::from(hi),
             ..Default::default() },
            st,
            t_st: 0,
        })
    }

    fn assert_tile(m: &Message, st: u8, t_st: u8, hi: u8) {
        match m {
            Message::Tile(t) => {
                assert_eq!(t.st, st, "st mismatch");
                assert_eq!(t.t_st, t_st, "t_st mismatch");
                assert_eq!(t.tile.data, u128::from(hi), "hi mismatch");
            }
            _ => panic!("expected Tile"),
        }
    }

    fn tile_full(st: u8, t_st: u8, _end: bool, data: u128) -> Message {
        Message::Tile(TaggedTile {
            tile: Tile { data , ..Default::default() },
            st,
            t_st,
        })
    }

    fn print_parallelize_outputs(label: &str, ch0: &[Message], ch1: &[Message]) {
        println!("{label} ch0 ({} msgs):", ch0.len());
        for (tick, m) in ch0.iter().enumerate() {
            match m {
                Message::Tile(t) => println!(
                    "  {label} tick={tick} ch=0 Tile st={} t_st={} data=0x{:032x}",
                    t.st, t.t_st, t.tile.data
                ),
                _ => println!("  {label} tick={tick} ch=0 {m:?}"),
            }
        }
        println!("{label} ch1 ({} msgs):", ch1.len());
        for (tick, m) in ch1.iter().enumerate() {
            match m {
                Message::Tile(t) => println!(
                    "  {label} tick={tick} ch=1 Tile st={} t_st={} data=0x{:032x}",
                    t.st, t.t_st, t.tile.data
                ),
                _ => println!("  {label} tick={tick} ch=1 {m:?}"),
            }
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

    /// Strip the trailing `Message::End` (which the new End-as-trailer convention
    /// guarantees on every channel) and return the data prefix.
    fn strip_trailing_end(msgs: &[Message]) -> Vec<Message> {
        assert!(
            matches!(msgs.last(), Some(Message::End)),
            "expected trailing Message::End, got {:?}",
            msgs.last()
        );
        msgs[..msgs.len() - 1].to_vec()
    }

    /// Build an iterator over `data` followed by exactly one trailing `Message::End`.
    fn data_then_end(data: Vec<Message>) -> Box<dyn Iterator<Item = Message>> {
        Box::new(data.into_iter().chain(std::iter::once(Message::End)))
    }

    #[test]
    fn parallelize_matches_tmp_py_st0() {

        // KH: This one seems fine.

        let mut pb = ProgramBuilder::default();
        let (s_in, r_in) = pb.unbounded();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();

        let logical = vec![
            pair(0, 0),
            pair(0, 1),
            pair(0, 0),
            pair(0, 2),
        ];
        pb.add_child(GeneratorContext::new(
            move || data_then_end(logical.clone()),
            s_in,
        ));

        let c0 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let c1 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r0, c0.clone()));
        pb.add_child(Collector::new(r1, c1.clone()));
        pb.add_child(Parallelize::new(r_in, vec![s0, s1], 2, [2, 2]));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v0 = strip_trailing_end(&c0.lock().unwrap());
        let v1 = strip_trailing_end(&c1.lock().unwrap());
        let expect_v0: [(u8, u8, u8); 2] = [(1, 0, 0), (2, 0, 0)];
        let expect_v1: [(u8, u8, u8); 2] = [(1, 0, 1), (2, 0, 2)];
        assert_eq!(v0.len(), expect_v0.len());
        assert_eq!(v1.len(), expect_v1.len());
        for (i, &(st, t_st, hi)) in expect_v0.iter().enumerate() {
            assert_tile(&v0[i], st, t_st, hi);
        }
        for (i, &(st, t_st, hi)) in expect_v1.iter().enumerate() {
            assert_tile(&v1[i], st, t_st, hi);
        }
    }

    #[test]
    fn parallelize_matches_tmp_py_st1() {

        // KH: This one seems fine.

        let mut pb = ProgramBuilder::default();
        let (s_in, r_in) = pb.unbounded();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();

        let logical = vec![
            pair(1, 0),
            pair(1, 1),
            pair(1, 0),
            pair(1, 2),
        ];
        pb.add_child(GeneratorContext::new(
            move || data_then_end(logical.clone()),
            s_in,
        ));

        let c0 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let c1 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r0, c0.clone()));
        pb.add_child(Collector::new(r1, c1.clone()));
        pb.add_child(Parallelize::new(r_in, vec![s0, s1], 2, [2, 2]));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v0 = strip_trailing_end(&c0.lock().unwrap());
        let v1 = strip_trailing_end(&c1.lock().unwrap());
        let expect_v0: [(u8, u8, u8); 2] = [(1, 0, 0), (2, 0, 0)];
        let expect_v1: [(u8, u8, u8); 2] = [(1, 0, 1), (2, 0, 2)];
        assert_eq!(v0.len(), expect_v0.len());
        assert_eq!(v1.len(), expect_v1.len());
        for (i, &(st, t_st, hi)) in expect_v0.iter().enumerate() {
            assert_tile(&v0[i], st, t_st, hi);
        }
        for (i, &(st, t_st, hi)) in expect_v1.iter().enumerate() {
            assert_tile(&v1[i], st, t_st, hi);
        }
    }

    #[test]
    fn parallelize_tmp_py_st4_eight_tiles() {

        // KH: This one seems fine.

        let mut pb = ProgramBuilder::default();
        let (s_in, r_in) = pb.unbounded();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();

        let logical = vec![
            pair(4, 0),
            pair(4, 0),
            pair(4, 0),
            pair(4, 1),
            pair(4, 0),
            pair(4, 0),
            pair(4, 0),
            pair(4, 2),
        ];
        pb.add_child(GeneratorContext::new(
            move || data_then_end(logical.clone()),
            s_in,
        ));

        let c0 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let c1 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r0, c0.clone()));
        pb.add_child(Collector::new(r1, c1.clone()));
        pb.add_child(Parallelize::new(r_in, vec![s0, s1], 2, [4, 4]));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v0 = strip_trailing_end(&c0.lock().unwrap());
        let v1 = strip_trailing_end(&c1.lock().unwrap());
        let expect_v0: [(u8, u8, u8); 4] = [(0, 0, 0), (1, 0, 0), (0, 0, 0), (1, 0, 0)];
        let expect_v1: [(u8, u8, u8); 4] = [(0, 0, 0), (1, 0, 1), (0, 0, 0), (1, 0, 2)];
        assert_eq!(v0.len(), expect_v0.len());
        assert_eq!(v1.len(), expect_v1.len());
        for (i, &(st, t_st, hi)) in expect_v0.iter().enumerate() {
            assert_tile(&v0[i], st, t_st, hi);
        }
        for (i, &(st, t_st, hi)) in expect_v1.iter().enumerate() {
            assert_tile(&v1[i], st, t_st, hi);
        }
    }

    #[test]
    fn parallelize_grid_2x4_pf2_streaming() {
        let mut pb = ProgramBuilder::default();
        let (s_in, r_in) = pb.unbounded();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();

        let row0 = vec![pair(0, 0), pair(0, 0), pair(0, 0), pair(0, 1)];
        let row1 = vec![pair(0, 0), pair(0, 0), pair(0, 0), pair(0, 2)];
        let logical: Vec<_> = row0.into_iter().chain(row1).collect();

        pb.add_child(GeneratorContext::new(
            move || data_then_end(logical.clone()),
            s_in,
        ));

        let c0 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let c1 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r0, c0.clone()));
        pb.add_child(Collector::new(r1, c1.clone()));
        pb.add_child(Parallelize::new(r_in, vec![s0, s1], 2, [2, 4]));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v0 = strip_trailing_end(&c0.lock().unwrap());
        let v1 = strip_trailing_end(&c1.lock().unwrap());
        let expect_v0: [(u8, u8, u8); 4] = [(0, 0, 0), (1, 0, 0), (0, 0, 0), (2, 0, 0)];
        let expect_v1: [(u8, u8, u8); 4] = [(0, 0, 0), (1, 0, 1), (0, 0, 0), (2, 0, 2)];
        assert_eq!(v0.len(), expect_v0.len());
        assert_eq!(v1.len(), expect_v1.len());
        for (i, &(st, t_st, hi)) in expect_v0.iter().enumerate() {
            assert_tile(&v0[i], st, t_st, hi);
        }
        for (i, &(st, t_st, hi)) in expect_v1.iter().enumerate() {
            assert_tile(&v1[i], st, t_st, hi);
        }
    }

    #[test]
    fn parallelize_grid_4x4_pf2_streaming() {
        let mut pb = ProgramBuilder::default();
        let (s_in, r_in) = pb.unbounded();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();

        let row01 = vec![pair(0, 0), pair(0, 0), pair(0, 0), pair(0, 1)];
        let row2 = vec![pair(0, 0), pair(0, 0), pair(0, 0), pair(0, 2)];
        let mut logical = Vec::new();
        logical.extend(row01.iter().cloned());
        logical.extend(row01.iter().cloned());
        logical.extend(row01.iter().cloned());
        logical.extend(row2.iter().cloned());

        pb.add_child(GeneratorContext::new(
            move || data_then_end(logical.clone()),
            s_in,
        ));

        let c0 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let c1 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r0, c0.clone()));
        pb.add_child(Collector::new(r1, c1.clone()));
        pb.add_child(Parallelize::new(r_in, vec![s0, s1], 2, [4, 4]));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v0 = strip_trailing_end(&c0.lock().unwrap());
        let v1 = strip_trailing_end(&c1.lock().unwrap());
        let expect_v0: [(u8, u8, u8); 8] = [
            (0, 0, 0),
            (1, 0, 0),
            (0, 0, 0),
            (1, 0, 0),
            (0, 0, 0),
            (1, 0, 0),
            (0, 0, 0),
            (2, 0, 0),
        ];
        let expect_v1: [(u8, u8, u8); 8] = [
            (0, 0, 0),
            (1, 0, 1),
            (0, 0, 0),
            (1, 0, 1),
            (0, 0, 0),
            (1, 0, 1),
            (0, 0, 0),
            (2, 0, 2),
        ];
        assert_eq!(v0.len(), expect_v0.len());
        assert_eq!(v1.len(), expect_v1.len());
        for (i, &(st, t_st, hi)) in expect_v0.iter().enumerate() {
            assert_tile(&v0[i], st, t_st, hi);
        }
        for (i, &(st, t_st, hi)) in expect_v1.iter().enumerate() {
            assert_tile(&v1[i], st, t_st, hi);
        }
    }

    #[test]
    fn parallelize_then_serialize_pf2() {
        let mut pb = ProgramBuilder::default();
        let (s_in, r_in) = pb.unbounded();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();
        let (s_m, r_m) = pb.unbounded();

        let logical = vec![
            pair(0, 0),
            pair(0, 1),
            pair(0, 0),
            pair(0, 2),
        ];
        pb.add_child(GeneratorContext::new(
            move || data_then_end(logical.clone()),
            s_in,
        ));

        let merged = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_m, merged.clone()));
        pb.add_child(Serialize::new(vec![r0, r1], s_m, 2));
        pb.add_child(Parallelize::new(r_in, vec![s0, s1], 2, [2, 2]));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = strip_trailing_end(&merged.lock().unwrap());
        let expect: [(u8, u8, u8); 4] = [(0, 0, 0), (1, 0, 1), (0, 0, 0), (2, 0, 2)];
        assert_eq!(v.len(), expect.len());
        for (i, &(st, t_st, hi)) in expect.iter().enumerate() {
            assert_tile(&v[i], st, t_st, hi);
        }
    }

    #[test]
    fn parallelize_then_serialize_pf2_logical_tile_size_2x4() {
        let mut pb = ProgramBuilder::default();
        let (s_in, r_in) = pb.unbounded();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();
        let (s_m, r_m) = pb.unbounded();

        let row0 = vec![pair(0, 0), pair(0, 0), pair(0, 0), pair(0, 1)];
        let row1 = vec![pair(0, 0), pair(0, 0), pair(0, 0), pair(0, 2)];
        let logical: Vec<_> = row0.into_iter().chain(row1).collect();

        pb.add_child(GeneratorContext::new(
            move || data_then_end(logical.clone()),
            s_in,
        ));

        let merged = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_m, merged.clone()));
        pb.add_child(Serialize::new(vec![r0, r1], s_m, 2));
        pb.add_child(Parallelize::new(r_in, vec![s0, s1], 2, [2, 4]));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = strip_trailing_end(&merged.lock().unwrap());
        let expect: [(u8, u8, u8); 8] = [
            (0, 0, 0),
            (0, 0, 0),
            (0, 0, 0),
            (1, 0, 1),
            (0, 0, 0),
            (0, 0, 0),
            (0, 0, 0),
            (2, 0, 2),
        ];
        assert_eq!(v.len(), expect.len());
        for (i, &(st, t_st, hi)) in expect.iter().enumerate() {
            assert_tile(&v[i], st, t_st, hi);
        }
    }

    #[test]
    fn parallelize_then_serialize_pf2_logical_tile_size_4() {
        let mut pb = ProgramBuilder::default();
        let (s_in, r_in) = pb.unbounded();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();
        let (s_m, r_m) = pb.unbounded();

        let logical = vec![
            pair(0, 0),
            pair(0, 0),
            pair(0, 0),
            pair(0, 1),
            pair(0, 0),
            pair(0, 0),
            pair(0, 0),
            pair(0, 1),
            pair(0, 0),
            pair(0, 0),
            pair(0, 0),
            pair(0, 1),
            pair(0, 0),
            pair(0, 0),
            pair(0, 0),
            pair(0, 2),
        ];
        pb.add_child(GeneratorContext::new(
            move || data_then_end(logical.clone()),
            s_in,
        ));

        let merged = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_m, merged.clone()));
        pb.add_child(Serialize::new(vec![r0, r1], s_m, 2));
        pb.add_child(Parallelize::new(r_in, vec![s0, s1], 2, [4, 4]));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = strip_trailing_end(&merged.lock().unwrap());
        let expect: [(u8, u8, u8); 16] = [
            (0, 0, 0),
            (0, 0, 0),
            (0, 0, 0),
            (1, 0, 1),
            (0, 0, 0),
            (0, 0, 0),
            (0, 0, 0),
            (1, 0, 1),
            (0, 0, 0),
            (0, 0, 0),
            (0, 0, 0),
            (1, 0, 1),
            (0, 0, 0),
            (0, 0, 0),
            (0, 0, 0),
            (2, 0, 2),
        ];
        assert_eq!(v.len(), expect.len());
        for (i, &(st, t_st, hi)) in expect.iter().enumerate() {
            assert_tile(&v[i], st, t_st, hi);
        }
    }

    /// Replay of trace lines from `terminals/9.txt` ticks 0–15 (ch 21): 16 tiles with `t_st: 3` on
    /// input (forwarded on output). Output `st` is the odometer offset. `logical_tile_size` [4, 4],
    /// `parallel_factor` 2 (see [`Self::parallelize_grid_4x4_pf2_streaming`]).
    #[test]
    fn parallelize_channel21_trace_tiny_linear_4x4_pf2() {
        let t_st = 3u8;
        let inputs: Vec<Message> = vec![
            tile_full(0, t_st, false, 0x0000_0000_0000_0000_0000_0000_3e9c03e1),
            tile_full(0, t_st, false, 0x0000_0000_0000_0000_0000_0000_bf851e33),
            tile_full(0, t_st, false, 0x0000_0000_0000_0000_0000_0000_3f401d92),
            tile_full(1, t_st, false, 0x0000_0000_0000_0000_0000_0000_3f70c8d9),
            tile_full(0, t_st, false, 0x0000_0000_0000_0000_0000_0000_bff9bb85),
            tile_full(0, t_st, false, 0x0000_0000_0000_0000_0000_0000_bfa6add1),
            tile_full(0, t_st, false, 0x0000_0000_0000_0000_0000_0000_3e02e898),
            tile_full(1, t_st, false, 0x0000_0000_0000_0000_0000_0000_bea1ea8d),
            tile_full(0, t_st, false, 0x0000_0000_0000_0000_0000_0000_bc89a295),
            tile_full(0, t_st, false, 0x0000_0000_0000_0000_0000_0000_bf5a6116),
            tile_full(0, t_st, false, 0x0000_0000_0000_0000_0000_0000_3f61203a),
            tile_full(1, t_st, false, 0x0000_0000_0000_0000_0000_0000_3f471d5f),
            tile_full(0, t_st, false, 0x0000_0000_0000_0000_0000_0000_3d873b1a),
            tile_full(0, t_st, false, 0x0000_0000_0000_0000_0000_0000_3f904971),
            tile_full(0, t_st, false, 0x0000_0000_0000_0000_0000_0000_3eef5d62),
            tile_full(5, t_st, true, 0x0000_0000_0000_0000_0000_0000_bf5bfa97),
        ];

        let mut pb = ProgramBuilder::default();
        let (s_in, r_in) = pb.unbounded();
        let (s0, r0) = pb.unbounded();
        let (s1, r1) = pb.unbounded();

        pb.add_child(GeneratorContext::new(
            move || data_then_end(inputs.clone()),
            s_in,
        ));

        let c0 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let c1 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r0, c0.clone()));
        pb.add_child(Collector::new(r1, c1.clone()));
        let logical_tile_size = [4usize, 4];
        let parallel_factor = 2usize;
        pb.add_child(Parallelize::new(
            r_in,
            vec![s0, s1],
            parallel_factor,
            logical_tile_size,
        ));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v0 = c0.lock().unwrap().clone();
        let v1 = c1.lock().unwrap().clone();
        print_parallelize_outputs("parallelize_channel21_trace", &v0, &v1);
    }
}

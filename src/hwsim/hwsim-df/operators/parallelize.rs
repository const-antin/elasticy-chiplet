//! [`Parallelize`] — streaming retag of each input [`Message::Tile`]: output carries the same
//! `st` and a derived **offset** in [`Tile::data`], then **broadcasts** that tile to every output
//! channel.
//!
//! The offset rule matches a small odometer (`i`, `j`) over one **dimension** of length
//! `logical_tile_size` (the modulus for `i` and `j`; same structure as `stream_parallelize`
//! in the project’s `tmp.py`):
//!
//! ```text
//! offset = 0
//! if i + parallel_factor >= logical_tile_size:
//!     offset += 1
//!     if j + 1 == parallel_factor:
//!         offset += 1 + st
//! j = (j + (1 if i + 1 == logical_tile_size else 0)) % logical_tile_size
//! i = (i + 1) % logical_tile_size
//! ```
//!
//! Input tile payload `hi` (existing [`Tile::data`]) does not affect the offset; only `st` does.
//! State between cycles is **`i`** and **`j`** (integer counters) plus channel wiring.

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
    orig_st: u8,
    data: Message,
) {
    let msg = match data {
        Message::Tile(t) => Message::Tile(TaggedTile {
            tile: Tile { data: t.tile.data },
            st: offset,
            t_st: orig_st,
            end: t.end,
        }),
        Message::Ref(r) => Message::Ref(Ref {
            id: r.id,
            st: offset,
            t_st: orig_st,
            stop: r.stop,
            end: r.end,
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
    /// Odometer dimension: both `i` and `j` wrap in `0..logical_tile_size` (not the micro-tile
    /// count along the full tensor).
    logical_tile_size: usize,
    /// Odometer `i` in `0..logical_tile_size` (see module doc).
    i: usize,
    /// Odometer `j` in `0..logical_tile_size`.
    j: usize,
}

impl Parallelize {
    pub fn new(
        data_input: dam::channel::Receiver<Message>,
        outputs: Vec<dam::channel::Sender<Message>>,
        parallel_factor: usize,
        logical_tile_size: usize,
    ) -> Self {
        assert!(parallel_factor >= 2, "Parallelize: parallel_factor must be >= 2");
        assert_eq!(
            outputs.len(),
            parallel_factor,
            "Parallelize: outputs.len() must equal parallel_factor"
        );
        assert!(
            logical_tile_size >= 1,
            "Parallelize: logical_tile_size must be >= 1"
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

    /// Next `(offset, i', j')` from current `(i, j)` and this tile’s `st` (Python `tmp.py`).
    fn step_odometer(&self, st: u8) -> (u128, usize, usize) {
        let l = self.logical_tile_size;
        let pf = self.parallel_factor;
        let i = self.i;
        let j = self.j;

        let mut offset: u32 = 0;
        if i + pf >= l {
            offset += 1;
            if j + 1 == l {
                offset = offset.saturating_add(1u32.saturating_add(u32::from(st)));
            }
        }
        let j_new = (j + usize::from(i + 1 == l)) % l;
        let i_new = (i + 1) % l;
        (u128::from(offset), i_new, j_new)
    }

}

impl Context for Parallelize {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            let output = self.i % self.parallel_factor;
            match self.data_input.peek() {
                PeekResult::Closed => return,
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let orig_st = match &el.data {
                        Message::Tile(t) => t.st,
                        Message::Ref(r) => r.st,
                        Message::End => 0,
                    };
                    let (offset, i_new, j_new) = self.step_odometer(orig_st);
                    self.i = i_new;
                    self.j = j_new;
                    let m = self.data_input.dequeue(&self.time).unwrap().data;
                    let offset_u8 = u8::try_from(offset).unwrap_or(u8::MAX);
                    send_msg(
                        &self.time,
                        &self.outputs[output],
                        offset_u8,
                        orig_st,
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
            },
            st,
            t_st: 0,
            end: false,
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
            move || Box::new(logical.clone().into_iter()),
            s_in,
        ));

        let c0 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let c1 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r0, c0.clone()));
        pb.add_child(Collector::new(r1, c1.clone()));
        pb.add_child(Parallelize::new(r_in, vec![s0, s1], 2, 2));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v0 = c0.lock().unwrap();
        let v1 = c1.lock().unwrap();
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
            move || Box::new(logical.clone().into_iter()),
            s_in,
        ));

        let c0 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let c1 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r0, c0.clone()));
        pb.add_child(Collector::new(r1, c1.clone()));
        pb.add_child(Parallelize::new(r_in, vec![s0, s1], 2, 2));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v0 = c0.lock().unwrap();
        let v1 = c1.lock().unwrap();
        let expect_v0: [(u8, u8, u8); 2] = [(1, 1, 0), (3, 1, 0)];
        let expect_v1: [(u8, u8, u8); 2] = [(1, 1, 1), (3, 1, 2)];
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
            move || Box::new(logical.clone().into_iter()),
            s_in,
        ));

        let c0 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let c1 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r0, c0.clone()));
        pb.add_child(Collector::new(r1, c1.clone()));
        pb.add_child(Parallelize::new(r_in, vec![s0, s1], 2, 4));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v0 = c0.lock().unwrap();
        let v1 = c1.lock().unwrap();
        let expect_v0: [(u8, u8, u8); 4] = [(0, 4, 0), (1, 4, 0), (0, 4, 0), (1, 4, 0)];
        let expect_v1: [(u8, u8, u8); 4] = [(0, 4, 0), (1, 4, 1), (0, 4, 0), (1, 4, 2)];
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

        // KH: I still have doubts here. I'm not 100% sure if this is correct.
        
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
            move || Box::new(logical.clone().into_iter()),
            s_in,
        ));

        let c0 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let c1 = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r0, c0.clone()));
        pb.add_child(Collector::new(r1, c1.clone()));
        pb.add_child(Parallelize::new(r_in, vec![s0, s1], 2, 4));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v0 = c0.lock().unwrap();
        let v1 = c1.lock().unwrap();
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
            move || Box::new(logical.clone().into_iter()),
            s_in,
        ));

        let merged = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_m, merged.clone()));
        pb.add_child(Serialize::new(vec![r0, r1], s_m, 2));
        pb.add_child(Parallelize::new(r_in, vec![s0, s1], 2, 2));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = merged.lock().unwrap();
        let expect: [(u8, u8, u8); 4] = [(0, 0, 0), (1, 0, 1), (0, 0, 0), (2, 0, 2)];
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
            move || Box::new(logical.clone().into_iter()),
            s_in,
        ));

        let merged = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_m, merged.clone()));
        pb.add_child(Serialize::new(vec![r0, r1], s_m, 2));
        pb.add_child(Parallelize::new(r_in, vec![s0, s1], 2, 4));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = merged.lock().unwrap();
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
}

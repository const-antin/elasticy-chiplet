#![allow(unused_imports)]

//! DAM [`Context`] for a weight-stationary systolic PE — see crate-level `operators` docs.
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

use crate::hwsim::hwsim_df::operators::types::BinaryTileFn;

// --- GemmNode (passthrough-style) / EagerMerge (round-robin) --------------

#[context_macro]
pub struct GemmNode {
    product: BinaryTileFn,
    accumulate: BinaryTileFn,
    in_a: Receiver<Message>,
    in_b: Receiver<Message>,
    in_c: Receiver<Message>,
    out_a: Sender<Message>,
    out_b: Sender<Message>,
    out_c: Sender<Message>,
    weight: Option<Tile>,
    loads_left: u8,
    /// Leftmost PE in its row: no partial-sum input, output product directly.
    is_left: bool,
    /// Topmost PE in its column: absorb activations, don't forward A downward.
    is_top: bool,
}

impl GemmNode {
    pub fn new(
        product: BinaryTileFn,
        accumulate: BinaryTileFn,
        num_weight_loads: u8,
        is_left: bool,
        is_top: bool,
        in_a: Receiver<Message>,
        in_b: Receiver<Message>,
        in_c: Receiver<Message>,
        out_a: Sender<Message>,
        out_b: Sender<Message>,
        out_c: Sender<Message>,
    ) -> Self {
        let s = Self {
            product,
            accumulate,
            in_a,
            in_b,
            in_c,
            out_a,
            out_b,
            out_c,
            weight: None,
            loads_left: num_weight_loads,
            is_left,
            is_top,
            context_info: ContextInfo::default(),
        };
        s.in_a.attach_receiver(&s);
        s.in_b.attach_receiver(&s);
        s.in_c.attach_receiver(&s);
        s.out_a.attach_sender(&s);
        s.out_b.attach_sender(&s);
        s.out_c.attach_sender(&s);
        s
    }
}

impl Context for GemmNode {
    fn init(&mut self) {}

    fn run(&mut self) {
        // Phase 1: Weight loading.
        // Cascade B tiles down the column. Forward all tiles except the last
        // one which becomes this PE's stationary weight (matches BSV
        // load_weights rule).
        loop {
            if self.loads_left == 0 {
                break;
            }
            match self.in_b.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.in_b.dequeue(&self.time).unwrap().data;
                    if matches!(m, Message::End) {
                        panic!(
                            "GemmNode: in_b ended with {} loads still pending",
                            self.loads_left
                        );
                    }
                    if let Message::Tile(t) = m {
                        self.loads_left = self.loads_left.saturating_sub(1);
                        if self.loads_left == 0 {
                            self.weight = Some(t.tile);
                        } else {
                            enqueue_now(&self.time, &self.out_b, m);
                        }
                    } else {
                        enqueue_now(&self.time, &self.out_b, m);
                    }
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => {
                    panic!("GemmNode: in_b closed without Message::End");
                }
            }
            self.time.incr_cycles(1);
        }

        if self.weight.is_none() {
            return;
        }

        // Phase 2: Compute. When all three inputs end, broadcast End on all
        // three outputs and exit.
        loop {
            match self.in_a.peek() {
                PeekResult::Closed => {
                    panic!("GemmNode: in_a closed without Message::End");
                }
                PeekResult::Nothing(t) => {
                    advance_on_nothing(&self.time, t);
                    continue;
                }
                PeekResult::Something(ea) => {
                    wait_until(&self.time, ea.time);
                    let ma = self.in_a.dequeue(&self.time).unwrap().data;
                    if matches!(ma, Message::End) {
                        // Forward `End` on outputs that bubble back to other
                        // PEs *before* draining the cascade inputs. Otherwise
                        // we'd deadlock with upstream PEs that are blocked
                        // waiting on `in_a` / `in_c` for their own `End`.
                        if !self.is_top {
                            enqueue_now(&self.time, &self.out_a, Message::End);
                        }
                        enqueue_now(&self.time, &self.out_c, Message::End);

                        // Drain in_b for its End trailer.
                        loop {
                            match self.in_b.peek() {
                                PeekResult::Closed => {
                                    panic!("GemmNode: in_b closed without Message::End");
                                }
                                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                                PeekResult::Something(e) => {
                                    wait_until(&self.time, e.time);
                                    let m = self.in_b.dequeue(&self.time).unwrap().data;
                                    if matches!(m, Message::End) {
                                        break;
                                    } else {
                                        panic!(
                                            "GemmNode: in_a ended but in_b still has data: {:?}",
                                            m
                                        );
                                    }
                                }
                            }
                        }
                        if !self.is_left {
                            loop {
                                match self.in_c.peek() {
                                    PeekResult::Closed => {
                                        panic!("GemmNode: in_c closed without Message::End");
                                    }
                                    PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                                    PeekResult::Something(e) => {
                                        wait_until(&self.time, e.time);
                                        let m = self.in_c.dequeue(&self.time).unwrap().data;
                                        if matches!(m, Message::End) {
                                            break;
                                        } else {
                                            panic!(
                                                "GemmNode: in_a ended but in_c still has data: {:?}",
                                                m
                                            );
                                        }
                                    }
                                }
                            }
                        }
                        // Forward `End` on out_b after the in_b drain so any
                        // downstream PE in the column observes it after all
                        // weight tiles have flowed through.
                        enqueue_now(&self.time, &self.out_b, Message::End);
                        if self.is_top {
                            // is_top PEs never wrote to out_a above; still
                            // need to emit the trailer.
                            enqueue_now(&self.time, &self.out_a, Message::End);
                        }
                        self.time.incr_cycles(1);
                        return;
                    }

                    let w = self.weight.unwrap();

                    if let Message::Tile(ta) = ma {
                        let pres = (self.product)(ta.tile, w);

                        if self.is_left {
                            enqueue_now(
                                &self.time,
                                &self.out_c,
                                Message::Tile(TaggedTile {
                                    tile: pres,
                                    st: ta.st,
                                    t_st: ta.t_st,
                                }),
                            );
                        } else {
                            let output = loop {
                                match self.in_c.peek() {
                                    PeekResult::Closed => {
                                        panic!("GemmNode: in_c closed without Message::End");
                                    }
                                    PeekResult::Nothing(t) => {
                                        advance_on_nothing(&self.time, t);
                                    }
                                    PeekResult::Something(ec) => {
                                        wait_until(&self.time, ec.time);
                                        let mc =
                                            self.in_c.dequeue(&self.time).unwrap().data;
                                        if matches!(mc, Message::End) {
                                            panic!("GemmNode: in_c ended before in_a");
                                        }
                                        if let Message::Tile(tc) = mc {
                                            let acc =
                                                (self.accumulate)(pres, tc.tile);
                                            break Message::Tile(TaggedTile {
                                                tile: acc,
                                                st: tc.st,
                                                t_st: tc.t_st,
                                            });
                                        }
                                        break mc;
                                    }
                                }
                            };
                            enqueue_now(&self.time, &self.out_c, output);
                        }

                        if !self.is_top {
                            enqueue_now(
                                &self.time,
                                &self.out_a,
                                Message::Tile(TaggedTile {
                                    tile: ta.tile,
                                    st: ta.st,
                                    t_st: ta.t_st,
                                }),
                            );
                        }
                    }
                    self.time.incr_cycles(1);
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use dam::simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions};
    use dam::utility_contexts::GeneratorContext;

    fn tile(v: u128) -> Message {
        Message::Tile(TaggedTile {
            tile: Tile { data: v , ..Default::default() },
            st: 0,
            t_st: 0,
        })
    }

    fn data_then_end(data: Vec<Message>) -> Box<dyn Iterator<Item = Message>> {
        Box::new(data.into_iter().chain(std::iter::once(Message::End)))
    }

    fn strip_trailing_end(msgs: &[Message]) -> Vec<Message> {
        assert!(
            matches!(msgs.last(), Some(Message::End)),
            "expected trailing Message::End, got {:?}",
            msgs.last()
        );
        msgs[..msgs.len() - 1].to_vec()
    }

    fn product_fn(a: Tile, b: Tile) -> Tile {
        Tile {
            data: a.data.wrapping_mul(b.data),
         ..Default::default() }
    }

    fn accumulate_fn(a: Tile, b: Tile) -> Tile {
        Tile {
            data: a.data.wrapping_add(b.data),
         ..Default::default() }
    }

    /// Collect all messages from a Receiver until it closes.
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

    /// Attach a no-op generator that only emits a single `Message::End` so the
    /// downstream GemmNode sees a properly terminated stream.
    fn dead_sender(pb: &mut ProgramBuilder, s: Sender<Message>) {
        pb.add_child(GeneratorContext::new(
            || Box::new(std::iter::once(Message::End)),
            s,
        ));
    }

    /// Attach a draining collector to a receiver so DAM sees it as connected.
    fn dead_receiver(pb: &mut ProgramBuilder, r: Receiver<Message>) {
        let sink = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r, sink));
    }

    /// Single leftmost+topmost PE (is_left=true, is_top=true, 1 weight load).
    /// Feed 1 weight tile on B, then 2 activation tiles on A.
    /// Expect 2 product tiles on C output, nothing on A/B output.
    #[test]
    fn single_pe_left_top() {
        let mut pb = ProgramBuilder::default();

        let (s_a, r_a) = pb.unbounded();
        let (s_b, r_b) = pb.unbounded();
        let (s_c, r_c) = pb.unbounded(); // dead psum input (is_left)
        let (s_out_a, r_out_a) = pb.unbounded(); // dead A out (is_top)
        let (s_out_b, r_out_b) = pb.unbounded();
        let (s_out_c, r_out_c) = pb.unbounded();

        let w: u128 = 3;
        let a1: u128 = 5;
        let a2: u128 = 7;

        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile(w)]),
            s_b,
        ));
        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile(a1), tile(a2)]),
            s_a,
        ));
        dead_sender(&mut pb, s_c);
        dead_receiver(&mut pb, r_out_a);

        let c_results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let b_results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));

        pb.add_child(Collector::new(r_out_c, c_results.clone()));
        pb.add_child(Collector::new(r_out_b, b_results.clone()));

        pb.add_child(GemmNode::new(
            product_fn,
            accumulate_fn,
            1,     // num_weight_loads
            true,  // is_left
            true,  // is_top
            r_a,
            r_b,
            r_c,
            s_out_a,
            s_out_b,
            s_out_c,
        ));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let executed = initialized.run(RunOptions::default());

        let c_out = strip_trailing_end(&c_results.lock().unwrap());
        assert_eq!(c_out.len(), 2, "expected 2 product outputs on C");
        assert_eq!(c_out[0], tile(a1.wrapping_mul(w)));
        assert_eq!(c_out[1], tile(a2.wrapping_mul(w)));

        // single weight load: last tile stored, not forwarded; only End remains
        let b_msgs = b_results.lock().unwrap();
        assert_eq!(b_msgs.len(), 1);
        assert!(matches!(b_msgs[0], Message::End));

        assert!(executed.elapsed_cycles().is_some());
    }

    /// 2x2 systolic array: 4 PEs wired as a grid.
    ///
    /// ```text
    ///        B0       B1
    ///         |        |
    ///  A0 -> PE(1,0) -> PE(1,1) -> out[1]   (bottom row, A enters here)
    ///         |a_out    |a_out
    ///        PE(0,0) -> PE(0,1) -> out[0]   (top row)
    /// ```
    ///
    /// B cascades down columns (row 0 gets 2 loads, row 1 gets 1 load).
    /// A enters from bottom (row 1), flows up to row 0 via a_out.
    /// Psum flows left to right within each row.
    #[test]
    fn systolic_2x2() {
        let mut pb = ProgramBuilder::default();

        // External inputs
        let (s_b0, r_b0) = pb.unbounded(); // B col 0 enters at top (row 0)
        let (s_b1, r_b1) = pb.unbounded(); // B col 1 enters at top (row 0)
        let (s_a0, r_a0) = pb.unbounded(); // A row 0 enters at bottom (row 1, col 0)
        let (s_a1, r_a1) = pb.unbounded(); // A row 1 enters at bottom (row 1, col 1)

        // Internal channels: B cascade (top -> bottom)
        let (s_b0_cascade, r_b0_cascade) = pb.unbounded(); // PE(0,0).out_b -> PE(1,0).in_b
        let (s_b1_cascade, r_b1_cascade) = pb.unbounded(); // PE(0,1).out_b -> PE(1,1).in_b

        // Internal channels: A cascade (bottom -> top)
        let (s_a0_cascade, r_a0_cascade) = pb.unbounded(); // PE(1,0).out_a -> PE(0,0).in_a
        let (s_a1_cascade, r_a1_cascade) = pb.unbounded(); // PE(1,1).out_a -> PE(0,1).in_a

        // Internal channels: psum (left -> right within row)
        let (s_psum_row0, r_psum_row0) = pb.unbounded(); // PE(0,0).out_c -> PE(0,1).in_c
        let (s_psum_row1, r_psum_row1) = pb.unbounded(); // PE(1,0).out_c -> PE(1,1).in_c

        // External outputs: rightmost column's psum_out
        let (s_out0, r_out0) = pb.unbounded(); // PE(0,1).out_c = output row 0
        let (s_out1, r_out1) = pb.unbounded(); // PE(1,1).out_c = output row 1

        // Dead channels for unused ports -- attach dummy contexts so DAM is happy
        let (dead_s_c00, r_dead_c00) = pb.unbounded();
        dead_sender(&mut pb, dead_s_c00);
        let (dead_s_c10, r_dead_c10) = pb.unbounded();
        dead_sender(&mut pb, dead_s_c10);
        let (s_dead_a00, r_dead_a00) = pb.unbounded();
        dead_receiver(&mut pb, r_dead_a00);
        let (s_dead_a01, r_dead_a01) = pb.unbounded();
        dead_receiver(&mut pb, r_dead_a01);
        let (s_dead_b10, r_dead_b10) = pb.unbounded();
        dead_receiver(&mut pb, r_dead_b10);
        let (s_dead_b11, r_dead_b11) = pb.unbounded();
        dead_receiver(&mut pb, r_dead_b11);

        // Weights: w00=2, w01=3, w10=5, w11=7
        // Row 0 PEs get 2 loads each (forward first, store second).
        // Row 1 PEs get 1 load each (store directly).
        // B col 0: [w00, w10], B col 1: [w01, w11]
        let w00: u128 = 2;
        let w10: u128 = 5;
        let w01: u128 = 3;
        let w11: u128 = 7;

        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile(w00), tile(w10)]),
            s_b0,
        ));
        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile(w01), tile(w11)]),
            s_b1,
        ));

        // Activations: a0=10, a1=20
        let act0: u128 = 10;
        let act1: u128 = 20;

        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile(act0)]),
            s_a0,
        ));
        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile(act1)]),
            s_a1,
        ));

        // PE(0,0): top-left. is_top=true, is_left=true, loads=2
        pb.add_child(GemmNode::new(
            product_fn, accumulate_fn, 2, true, true,
            r_a0_cascade, r_b0, r_dead_c00,
            s_dead_a00, s_b0_cascade, s_psum_row0,
        ));

        // PE(0,1): top-right. is_top=true, is_left=false, loads=2
        pb.add_child(GemmNode::new(
            product_fn, accumulate_fn, 2, false, true,
            r_a1_cascade, r_b1, r_psum_row0,
            s_dead_a01, s_b1_cascade, s_out0,
        ));

        // PE(1,0): bottom-left. is_top=false, is_left=true, loads=1
        pb.add_child(GemmNode::new(
            product_fn, accumulate_fn, 1, true, false,
            r_a0, r_b0_cascade, r_dead_c10,
            s_a0_cascade, s_dead_b10, s_psum_row1,
        ));

        // PE(1,1): bottom-right. is_top=false, is_left=false, loads=1
        pb.add_child(GemmNode::new(
            product_fn, accumulate_fn, 1, false, false,
            r_a1, r_b1_cascade, r_psum_row1,
            s_a1_cascade, s_dead_b11, s_out1,
        ));

        let out0_results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let out1_results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out0, out0_results.clone()));
        pb.add_child(Collector::new(r_out1, out1_results.clone()));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let executed = initialized.run(RunOptions::default());

        // Weight cascade: top PE forwards first tile down, stores last tile.
        //   B col 0 = [2, 5]: PE(0,0) forwards 2 -> PE(1,0) stores 2. PE(0,0) stores 5.
        //   B col 1 = [3, 7]: PE(0,1) forwards 3 -> PE(1,1) stores 3. PE(0,1) stores 7.
        //
        // Activation cascade: A enters bottom (row 1), flows up.
        //   A col 0: act0=10 -> PE(1,0), then PE(1,0) forwards A=10 up to PE(0,0).
        //   A col 1: act1=20 -> PE(1,1), then PE(1,1) forwards A=20 up to PE(0,1).
        //
        // Row 0: PE(0,0) product(10, 5)=50 -> PE(0,1) product(20, 7)=140, acc(140, 50) = 190
        // Row 1: PE(1,0) product(10, 2)=20 -> PE(1,1) product(20, 3)=60, acc(60, 20) = 80

        let r0 = strip_trailing_end(&out0_results.lock().unwrap());
        assert_eq!(r0.len(), 1, "row 0 should produce 1 output");
        if let Message::Tile(t) = r0[0] {
            assert_eq!(t.tile.data, 190, "row 0: acc(prod(20,7), prod(10,5))");
        } else {
            panic!("expected Tile message");
        }

        let r1 = strip_trailing_end(&out1_results.lock().unwrap());
        assert_eq!(r1.len(), 1, "row 1 should produce 1 output");
        if let Message::Tile(t) = r1[0] {
            assert_eq!(t.tile.data, 80, "row 1: acc(prod(20,3), prod(10,2))");
        } else {
            panic!("expected Tile message");
        }

        assert!(executed.elapsed_cycles().is_some());
    }
}

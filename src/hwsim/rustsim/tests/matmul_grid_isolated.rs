//! Isolated 2x2 systolic GEMM-node grid, built directly from raw
//! [`elasticy::elements::MatmulUnit`]s and wired by hand in exactly the same
//! topology as `config_6..config_9` in `examples/packed_configs.rs` (the
//! `MATMUL_0PRE_0POST` group's 4 `GemmNode` configs) -- but with no `Fabric`,
//! `Ingress`/`Egress`, or PMU/IO groups in the loop. This is the smallest
//! harness that still exercises the real cross-unit A/B/C cascade, useful for
//! isolating the packed_configs deadlock away from the rest of the mesh.
//!
//! Grid layout (matches `packed_configs.rs`'s `sid(N, MMU)` numbering):
//!
//!   MMU0 (is_left, is_top)  --c_row0-->  MMU1 (is_top)
//!      ^ a_col0                             ^ a_col1
//!      | b_col0                             | b_col1
//!   MMU2 (is_left)          --c_row1-->  MMU3
//!
//! `a_col*` carries A bottom->top within a column, `b_col*` carries the
//! cascaded weight top->bottom within a column, `c_row*` carries the running
//! partial sum left->right within a row -- see `MatmulUnit`'s `GemmNode`
//! module doc for why is_top/is_left gate those directions.
//!
//! Each unit has exactly one *external* input (the port a PMU would drive in
//! the full system): MMU0/MMU1 take weight externally, MMU2/MMU3 take A
//! externally. The A-side external ports (MMU2/MMU3) are fed exactly the
//! requested 7-value probe stream `[1, 4, 4, 2, 2, 2, 1]`. The weight-side
//! external ports (MMU0/MMU1) are fed the same probe padded with one trailing
//! `0`: MMU0/MMU1 have `num_weight_loads=2`, so raw weight elements are
//! consumed in *pairs* per usable stored tile -- 7 (odd) elements yields only
//! 3 complete pairs, good for 3*`size`(2) = 6 A-computations, one short of
//! the 7 A-tiles the bottom row forwards up, and permanently starves the top
//! row's 7th computation regardless of any weight-pipeline bug. Padding to 8
//! completes the last pair (4 usable weights, 8 computations of headroom)
//! without changing what the A-side ports receive.

use std::cell::RefCell;
use std::collections::VecDeque;
use std::rc::Rc;

use bsv_runtime::{Fifo, Module, Simulation};
use elasticy::configs::{GemmNodeConfig, ReconfigurableMatmulUnitConfig as Mm};
use elasticy::elements::{MatmulGemmState, MatmulUnit};
use elasticy::params::{NUM_PORTS, NUM_THREADS};
use elasticy::types::{
    ChannelMessage, ChannelMessageBody, ComputeType, Data, GlobalPortID, StreamID, Tile,
};

const PROBE: [i64; 7] = [1, 4, 4, 2, 2, 2, 1];
const WEIGHT_PROBE: [i64; 8] = [1, 4, 4, 2, 2, 2, 1, 0];

/// Every probe message shares this id: routing here is by wiring (shared
/// `Fifo`s), not by `GlobalPortID`, so its value is never inspected.
fn gid() -> GlobalPortID {
    GlobalPortID {
        sid: StreamID {
            id: 0,
            compute_type: ComputeType::MMU,
        },
        pid: 0,
    }
}

fn probe_stream(values: &[i64]) -> VecDeque<ChannelMessage> {
    let n = values.len();
    values
        .iter()
        .enumerate()
        .map(|(i, &v)| {
            let end = u8::from(i == n - 1);
            ChannelMessage::inner(Data::Tile(Tile::from_scalar(v)), 0, end, 0, gid())
        })
        .collect()
}

struct Source {
    pending: RefCell<VecDeque<ChannelMessage>>,
    out: Rc<Fifo<ChannelMessage>>,
}
impl Module for Source {
    fn eval(&self) {
        if self.out.not_full() {
            if let Some(m) = self.pending.borrow_mut().pop_front() {
                self.out.enq(m);
            }
        }
    }
    fn name(&self) -> &str {
        "Source"
    }
}

struct Sink {
    inp: Rc<Fifo<ChannelMessage>>,
    collected: Rc<RefCell<Vec<i64>>>,
}
impl Module for Sink {
    fn eval(&self) {
        if self.inp.not_empty() {
            if let ChannelMessageBody::Inner((Data::Tile(t), _, _, _)) = &self.inp.first().body {
                self.collected.borrow_mut().push(t.vals[0]);
            }
            self.inp.deq();
        }
    }
    fn name(&self) -> &str {
        "Sink"
    }
}

/// Fill the 4 physical port slots for one unit: `Some` slots use the given
/// (possibly shared) FIFO, `None` slots get a fresh, never-driven FIFO --
/// mirrors that `GemmNodeConfig` only wires up the ports its `is_left`/
/// `is_top` role actually uses.
fn ports(
    sim: &mut Simulation,
    mut slots: [Option<Rc<Fifo<ChannelMessage>>>; NUM_PORTS],
) -> Vec<Rc<Fifo<ChannelMessage>>> {
    let mut out = Vec::with_capacity(NUM_PORTS);
    for s in slots.iter_mut() {
        out.push(s.take().unwrap_or_else(|| sim.fifo()));
    }
    out
}

#[allow(clippy::too_many_arguments)]
fn build_mmu(
    sim: &mut Simulation,
    inputs: Vec<Rc<Fifo<ChannelMessage>>>,
    outputs: Vec<Rc<Fifo<ChannelMessage>>>,
    a_input_idx: usize,
    b_input_idx: usize,
    c_input_idx: usize,
    a_output_idx: usize,
    b_output_idx: usize,
    c_output_idx: usize,
    num_weight_loads: u8,
    size: u8,
    is_left: bool,
    is_top: bool,
) -> Rc<MatmulUnit> {
    let gemm = MatmulGemmState::new(sim);
    let unit = Rc::new(MatmulUnit::new(
        sim.reg_bank::<bool, NUM_THREADS>(true),
        inputs,
        outputs,
        gemm,
    ));
    unit.reconfigure(Some(Mm::GemmNode(GemmNodeConfig {
        a_input_idx,
        b_input_idx,
        c_input_idx,
        a_output_idx,
        b_output_idx,
        c_output_idx,
        num_weight_loads,
        size,
        is_left,
        is_top,
    })));
    sim.add_module(unit.clone());
    unit
}

#[test]
fn isolated_2x2_gemm_grid_probe() {
    let mut sim = Simulation::new();

    // Internal cascade links (see module doc for the direction each carries).
    let a_col0: Rc<Fifo<ChannelMessage>> = sim.fifo(); // MMU2 -> MMU0
    let a_col1: Rc<Fifo<ChannelMessage>> = sim.fifo(); // MMU3 -> MMU1
    let b_col0: Rc<Fifo<ChannelMessage>> = sim.fifo(); // MMU0 -> MMU2
    let b_col1: Rc<Fifo<ChannelMessage>> = sim.fifo(); // MMU1 -> MMU3
    let c_row0: Rc<Fifo<ChannelMessage>> = sim.fifo(); // MMU0 -> MMU1
    let c_row1: Rc<Fifo<ChannelMessage>> = sim.fifo(); // MMU2 -> MMU3

    // External entry points -- the ports a PMU would drive in the real system.
    let ext_a2: Rc<Fifo<ChannelMessage>> = sim.fifo(); // -> MMU2 (bottom-left) A
    let ext_a3: Rc<Fifo<ChannelMessage>> = sim.fifo(); // -> MMU3 (bottom-right) A
    let ext_b0: Rc<Fifo<ChannelMessage>> = sim.fifo(); // -> MMU0 (top-left) weight
    let ext_b1: Rc<Fifo<ChannelMessage>> = sim.fifo(); // -> MMU1 (top-right) weight

    // Final outputs -- real targets are PMU4/PMU5 in packed_configs.rs.
    let out_row0: Rc<Fifo<ChannelMessage>> = sim.fifo(); // MMU1.c_out
    let out_row1: Rc<Fifo<ChannelMessage>> = sim.fifo(); // MMU3.c_out

    for fifo in [&ext_a2, &ext_a3] {
        sim.add_module(Rc::new(Source {
            pending: RefCell::new(probe_stream(&PROBE)),
            out: fifo.clone(),
        }));
    }
    for fifo in [&ext_b0, &ext_b1] {
        sim.add_module(Rc::new(Source {
            pending: RefCell::new(probe_stream(&WEIGHT_PROBE)),
            out: fifo.clone(),
        }));
    }

    // MMU0 (top-left, is_left, is_top): a_in=0 b_in=1 c_in=2(unused); a_out=1(unused) b_out=2 c_out=0.
    let inputs0 = ports(
        &mut sim,
        [Some(a_col0.clone()), Some(ext_b0.clone()), None, None],
    );
    let outputs0 = ports(
        &mut sim,
        [Some(c_row0.clone()), None, Some(b_col0.clone()), None],
    );
    let mmu0 = build_mmu(
        &mut sim, inputs0, outputs0, 0, 1, 2, 1, 2, 0, 2, 2, true, true,
    );

    // MMU1 (top-right, is_top): a_in=2 b_in=1 c_in=0; a_out=1(unused) b_out=0 c_out=3.
    let inputs1 = ports(
        &mut sim,
        [
            Some(c_row0.clone()),
            Some(ext_b1.clone()),
            Some(a_col1.clone()),
            None,
        ],
    );
    let outputs1 = ports(
        &mut sim,
        [Some(b_col1.clone()), None, None, Some(out_row0.clone())],
    );
    let mmu1 = build_mmu(
        &mut sim, inputs1, outputs1, 2, 1, 0, 1, 0, 3, 2, 2, false, true,
    );

    // MMU2 (bottom-left, is_left): a_in=3 b_in=2 c_in=0(unused); a_out=0 b_out=2(unused) c_out=1.
    let inputs2 = ports(
        &mut sim,
        [None, None, Some(b_col0.clone()), Some(ext_a2.clone())],
    );
    let outputs2 = ports(
        &mut sim,
        [Some(a_col0.clone()), Some(c_row1.clone()), None, None],
    );
    let mmu2 = build_mmu(
        &mut sim, inputs2, outputs2, 3, 2, 0, 0, 2, 1, 1, 2, true, false,
    );

    // MMU3 (bottom-right): a_in=2 b_in=0 c_in=1; a_out=2 b_out=0(unused) c_out=1.
    let inputs3 = ports(
        &mut sim,
        [
            Some(b_col1.clone()),
            Some(c_row1.clone()),
            Some(ext_a3.clone()),
            None,
        ],
    );
    let outputs3 = ports(
        &mut sim,
        [None, Some(out_row1.clone()), Some(a_col1.clone()), None],
    );
    let mmu3 = build_mmu(
        &mut sim, inputs3, outputs3, 2, 0, 1, 2, 0, 1, 1, 2, false, false,
    );

    let collected0: Rc<RefCell<Vec<i64>>> = Rc::new(RefCell::new(Vec::new()));
    let collected1: Rc<RefCell<Vec<i64>>> = Rc::new(RefCell::new(Vec::new()));
    sim.add_module(Rc::new(Sink {
        inp: out_row0.clone(),
        collected: collected0.clone(),
    }));
    sim.add_module(Rc::new(Sink {
        inp: out_row1.clone(),
        collected: collected1.clone(),
    }));

    let units = [
        ("MMU0", mmu0.clone()),
        ("MMU1", mmu1.clone()),
        ("MMU2", mmu2.clone()),
        ("MMU3", mmu3.clone()),
    ];
    // Checkpointed rather than one `run_until`, so a stall is visible as a
    // per-port queue-depth snapshot instead of only a final timeout.
    let mut finished = false;
    for _ in 0..10 {
        sim.run(200);
        finished = units
            .iter()
            .all(|(_, u)| u.all_outputs_end_token_dequeued());
        eprintln!(
            "[cycle {}] ext_a2={} ext_a3={} ext_b0={} ext_b1={}  a_col0={} a_col1={} b_col0={} b_col1={} c_row0={} c_row1={}  out_row0={} out_row1={}",
            sim.cycle(), ext_a2.len(), ext_a3.len(), ext_b0.len(), ext_b1.len(),
            a_col0.len(), a_col1.len(), b_col0.len(), b_col1.len(), c_row0.len(), c_row1.len(),
            out_row0.len(), out_row1.len(),
        );
        if finished {
            break;
        }
    }

    if !finished {
        eprintln!(
            "== isolated 2x2 GEMM grid did not finish by cycle {} ==",
            sim.cycle()
        );
        for (name, u) in &units {
            eprintln!(
                "  {name}: all_outputs_end_token_dequeued={}",
                u.all_outputs_end_token_dequeued()
            );
        }
        eprintln!(
            "  queue depths: a_col0={} a_col1={} b_col0={} b_col1={} c_row0={} c_row1={} out_row0={} out_row1={}",
            a_col0.len(), a_col1.len(), b_col0.len(), b_col1.len(),
            c_row0.len(), c_row1.len(), out_row0.len(), out_row1.len(),
        );
        eprintln!("  out_row0 so far: {:?}", collected0.borrow());
        eprintln!("  out_row1 so far: {:?}", collected1.borrow());
    }
    assert!(
        finished,
        "isolated 2x2 GEMM grid should finish within 2000 cycles"
    );

    println!("out_row0 (MMU1.c_out): {:?}", collected0.borrow());
    println!("out_row1 (MMU3.c_out): {:?}", collected1.borrow());
}

//! 2-way parallel GEMM: C[M,N] = A[M,K] @ W[N,K]^T
//!
//! Mirrors the `matmul_parallel_factor=2` path in elasticy-integrated's
//! `Linear` kernel.  Two concurrent BinaryMap(mul) + Accum(K-reduce) pipelines
//! each handle half the output columns:
//!
//!   StreamSource(A) ──► Broadcast ──► a0 ──► MatmulUnit_0(mul) ──► Accum_0 ──► Sink_0
//!                                └──► a1 ──► MatmulUnit_1(mul) ──► Accum_1 ──► Sink_1
//!   StreamSource(W0) ──────────────────────► MatmulUnit_0
//!   StreamSource(W1) ────────────────────────────────────────► MatmulUnit_1
//!
//! Stream shape per lane: [M, N/2, K] — each A[m] row is repeated N/2 times
//! so it can be paired with every W[n][k] for that lane's N slice.
//! Accum(rank=1) folds the K inner dimension into one dot-product result.
//!
//! Run with:  cargo run -p elasticy --example par_gemm

use std::cell::RefCell;
use std::collections::VecDeque;
use std::rc::Rc;
use std::time::Instant;

use bsv_runtime::{Fifo, Module, Simulation};
use elasticy::configs::{
    AccumulateConfig, BinaryMapConfig, BroadcastConfig, Opcode,
    ReconfigurableComputeUnitConfig as Cu, ReconfigurableMatmulUnitConfig as MmCfg,
    ReconfigurableMetaUnitConfig as Mu,
};
use elasticy::elements::{MatmulGemmState, MatmulUnit, MetaUnit, MetaUnitExtra, ScalarUnit};
use elasticy::params::{NUM_PORTS, NUM_THREADS};
use elasticy::types::{
    ChannelMessage, ChannelMessageBody, ComputeType, Data, GlobalPortID, StreamID, Tile,
};

// ---------------------------------------------------------------------------
// Mini I/O helpers (same pattern as ModernHeteroSystem's IoInput/IoOutput)
// ---------------------------------------------------------------------------

struct StreamSource {
    data: RefCell<VecDeque<ChannelMessage>>,
    out: Rc<Fifo<ChannelMessage>>,
}
impl Module for StreamSource {
    fn eval(&self) {
        if self.out.not_full() {
            if let Some(msg) = self.data.borrow_mut().pop_front() {
                self.out.enq(msg);
            }
        }
    }
    fn name(&self) -> &str {
        "StreamSource"
    }
}

struct StreamSink {
    inp: Rc<Fifo<ChannelMessage>>,
    collected: Rc<RefCell<Vec<i64>>>,
}
impl Module for StreamSink {
    fn eval(&self) {
        if self.inp.not_empty() {
            if let ChannelMessageBody::Inner((Data::Tile(t), _, _, _)) = &self.inp.first().body {
                self.collected.borrow_mut().push(t.vals[0]);
            }
            self.inp.deq();
        }
    }
    fn name(&self) -> &str {
        "StreamSink"
    }
}

// ---------------------------------------------------------------------------
// Stream construction
// ---------------------------------------------------------------------------

fn gid(id: u32) -> GlobalPortID {
    GlobalPortID {
        sid: StreamID {
            id,
            compute_type: ComputeType::CU,
        },
        pid: 0,
    }
}

fn smsg(v: i64, st: u8, end: u8, id: GlobalPortID) -> ChannelMessage {
    ChannelMessage::inner(Data::Tile(Tile::from_scalar(v)), st, end, 0, id)
}

/// Build the [M, N_half, K] A stream: each A[m] row is repeated `n_half` times.
/// Stop tokens: st=1 at K boundary, st=2 at last K/N boundary in a row.
fn build_a_stream(a: &[Vec<i64>], n_half: usize, id: GlobalPortID) -> VecDeque<ChannelMessage> {
    let m = a.len();
    let k = a[0].len();
    let mut msgs = VecDeque::new();
    for mi in 0..m {
        for nrep in 0..n_half {
            for ki in 0..k {
                let k_end = ki == k - 1;
                let n_end = nrep == n_half - 1;
                let m_end = mi == m - 1;
                let st = if k_end {
                    if n_end {
                        2
                    } else {
                        1
                    }
                } else {
                    0
                };
                let end = u8::from(k_end && n_end && m_end);
                msgs.push_back(smsg(a[mi][ki], st, end, id));
            }
        }
    }
    msgs
}

/// Build the [M, N_half, K] W stream for weight rows `w_start..w_end`, repeated M times.
fn build_w_stream(
    w: &[Vec<i64>],
    m: usize,
    w_start: usize,
    w_end: usize,
    id: GlobalPortID,
) -> VecDeque<ChannelMessage> {
    let n_half = w_end - w_start;
    let k = w[0].len();
    let mut msgs = VecDeque::new();
    for mi in 0..m {
        for ni in w_start..w_end {
            let nrep = ni - w_start;
            for ki in 0..k {
                let k_end = ki == k - 1;
                let n_end = nrep == n_half - 1;
                let m_end = mi == m - 1;
                let st = if k_end {
                    if n_end {
                        2
                    } else {
                        1
                    }
                } else {
                    0
                };
                let end = u8::from(k_end && n_end && m_end);
                msgs.push_back(smsg(w[ni][ki], st, end, id));
            }
        }
    }
    msgs
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

/// Pad a port vector to NUM_PORTS with fresh (unused) FIFOs.
fn pad_ports(
    sim: &mut Simulation,
    mut v: Vec<Rc<Fifo<ChannelMessage>>>,
) -> Vec<Rc<Fifo<ChannelMessage>>> {
    while v.len() < NUM_PORTS {
        v.push(sim.fifo());
    }
    v
}

// ---------------------------------------------------------------------------
// Main
// ---------------------------------------------------------------------------

fn main() {
    let m = 64usize;
    let n = 64usize;
    let k = 64usize;
    let n_half = n / 2;

    // Pseudo-random small-integer matrices (deterministic).
    let a: Vec<Vec<i64>> = (0..m)
        .map(|i| (0..k).map(|j| ((i * 7 + j * 3) % 8) as i64).collect())
        .collect();
    let w: Vec<Vec<i64>> = (0..n)
        .map(|i| (0..k).map(|j| ((i * 5 + j * 11) % 8) as i64).collect())
        .collect();

    // Reference: C[m][n] = Σ_k A[m,k] * W[n,k]
    let expected: Vec<Vec<i64>> = (0..m)
        .map(|mi| {
            (0..n)
                .map(|ni| (0..k).map(|ki| a[mi][ki] * w[ni][ki]).sum())
                .collect()
        })
        .collect();

    let mut sim = Simulation::new();

    // Key FIFOs
    let a_raw: Rc<Fifo<ChannelMessage>> = sim.fifo(); // A source → Broadcast
    let a0: Rc<Fifo<ChannelMessage>> = sim.fifo(); // Broadcast → lane 0
    let a1: Rc<Fifo<ChannelMessage>> = sim.fifo(); // Broadcast → lane 1
    let b0: Rc<Fifo<ChannelMessage>> = sim.fifo(); // W[0..N/2] → lane 0
    let b1: Rc<Fifo<ChannelMessage>> = sim.fifo(); // W[N/2..N] → lane 1
    let prod0: Rc<Fifo<ChannelMessage>> = sim.fifo(); // lane 0 mul → accum
    let prod1: Rc<Fifo<ChannelMessage>> = sim.fifo(); // lane 1 mul → accum
    let out0: Rc<Fifo<ChannelMessage>> = sim.fifo(); // lane 0 result
    let out1: Rc<Fifo<ChannelMessage>> = sim.fifo(); // lane 1 result

    // Stream sources
    sim.add_module(Rc::new(StreamSource {
        data: RefCell::new(build_a_stream(&a, n_half, gid(1))),
        out: a_raw.clone(),
    }));
    sim.add_module(Rc::new(StreamSource {
        data: RefCell::new(build_w_stream(&w, m, 0, n_half, gid(2))),
        out: b0.clone(),
    }));
    sim.add_module(Rc::new(StreamSource {
        data: RefCell::new(build_w_stream(&w, m, n_half, n, gid(3))),
        out: b1.clone(),
    }));

    // Broadcast MetaUnit: A → [lane0, lane1]
    let mut bc_out_idx = [None; NUM_PORTS];
    bc_out_idx[0] = Some(0);
    bc_out_idx[1] = Some(1);
    let bc_extra = MetaUnitExtra::new(&mut sim);
    let bc = Rc::new(MetaUnit::new(
        sim.reg_bank::<u8, NUM_THREADS>(0),
        sim.reg_bank::<u16, NUM_THREADS>(0),
        sim.reg_bank::<bool, NUM_THREADS>(false),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        bc_extra,
        pad_ports(&mut sim, vec![a_raw.clone()]),
        pad_ports(&mut sim, vec![a0.clone(), a1.clone()]),
        Rc::new(RefCell::new(Vec::new())),
        gid(0),
    ));
    bc.reconfigure(Some(Mu::Broadcast(BroadcastConfig {
        input_idx: 0,
        output_idx: bc_out_idx,
    })));
    sim.add_module(bc);

    // Lane 0: element-wise multiply A * W
    let gemm0 = MatmulGemmState::new(&mut sim);
    let mm0 = Rc::new(MatmulUnit::new(
        sim.reg_bank::<bool, NUM_THREADS>(true),
        pad_ports(&mut sim, vec![a0.clone(), b0.clone()]),
        pad_ports(&mut sim, vec![prod0.clone()]),
        gemm0,
    ));
    mm0.reconfigure(Some(MmCfg::BinaryMap(BinaryMapConfig {
        opc: Opcode::MulBf16,
        input_idx: [0, 1],
        output_idx: 0,
    })));
    sim.add_module(mm0);

    // Lane 1: element-wise multiply A * W
    let gemm1 = MatmulGemmState::new(&mut sim);
    let mm1 = Rc::new(MatmulUnit::new(
        sim.reg_bank::<bool, NUM_THREADS>(true),
        pad_ports(&mut sim, vec![a1.clone(), b1.clone()]),
        pad_ports(&mut sim, vec![prod1.clone()]),
        gemm1,
    ));
    mm1.reconfigure(Some(MmCfg::BinaryMap(BinaryMapConfig {
        opc: Opcode::MulBf16,
        input_idx: [0, 1],
        output_idx: 0,
    })));
    sim.add_module(mm1);

    // Lane 0: K-accumulate (dot product)
    let acc0 = Rc::new(ScalarUnit::new(
        sim.reg_bank::<Option<Tile>, NUM_THREADS>(None),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        pad_ports(&mut sim, vec![prod0.clone()]),
        pad_ports(&mut sim, vec![out0.clone()]),
        gid(0),
    ));
    acc0.reconfigure(Some(Cu::Accum(AccumulateConfig {
        opc: Opcode::AddBf16,
        rank: 1,
        init: 0,
        input_idx: 0,
        output_idx: 0,
    })));
    sim.add_module(acc0);

    // Lane 1: K-accumulate (dot product)
    let acc1 = Rc::new(ScalarUnit::new(
        sim.reg_bank::<Option<Tile>, NUM_THREADS>(None),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        pad_ports(&mut sim, vec![prod1.clone()]),
        pad_ports(&mut sim, vec![out1.clone()]),
        gid(1),
    ));
    acc1.reconfigure(Some(Cu::Accum(AccumulateConfig {
        opc: Opcode::AddBf16,
        rank: 1,
        init: 0,
        input_idx: 0,
        output_idx: 0,
    })));
    sim.add_module(acc1);

    // Collect outputs
    let coll0: Rc<RefCell<Vec<i64>>> = Rc::new(RefCell::new(Vec::new()));
    let coll1: Rc<RefCell<Vec<i64>>> = Rc::new(RefCell::new(Vec::new()));
    sim.add_module(Rc::new(StreamSink {
        inp: out0.clone(),
        collected: coll0.clone(),
    }));
    sim.add_module(Rc::new(StreamSink {
        inp: out1.clone(),
        collected: coll1.clone(),
    }));

    // Run until both lanes have produced all M×N_half outputs (or cycle cap).
    let total_per_lane = m * n_half;
    let max_cycles = (m * n_half * k * 4 + 1000) as u64;
    let c0 = coll0.clone();
    let c1 = coll1.clone();
    let start = Instant::now();
    sim.run_until(max_cycles, || {
        c0.borrow().len() >= total_per_lane && c1.borrow().len() >= total_per_lane
    });
    let elapsed = start.elapsed();
    let cycles = sim.cycle();

    // Verify against reference
    let lane0 = coll0.borrow();
    let lane1 = coll1.borrow();
    let mut correct = true;
    for mi in 0..m {
        for ni in 0..n_half {
            let got0 = lane0.get(mi * n_half + ni).copied().unwrap_or(i64::MIN);
            let exp0 = expected[mi][ni];
            if got0 != exp0 {
                correct = false;
                if mi < 2 {
                    eprintln!("MISMATCH lane0 [{mi},{ni}]: got={got0} exp={exp0}");
                }
            }
            let got1 = lane1.get(mi * n_half + ni).copied().unwrap_or(i64::MIN);
            let exp1 = expected[mi][ni + n_half];
            if got1 != exp1 {
                correct = false;
                if mi < 2 {
                    eprintln!("MISMATCH lane1 [{mi},{ni}]: got={got1} exp={exp1}");
                }
            }
        }
    }

    let cps = cycles as f64 / elapsed.as_secs_f64();
    println!(
        "par_gemm  {}×{}×{}  (2-way parallel, {n_half} N-cols/lane)",
        m, n, k
    );
    println!("  sim cycles   : {cycles}");
    println!("  wall time    : {:.2} ms", elapsed.as_millis());
    println!("  cycles/sec   : {:.2e}", cps);
    println!("  correct      : {correct}");
    println!("  lane0 outputs: {} / {total_per_lane}", lane0.len());
    println!("  lane1 outputs: {} / {total_per_lane}", lane1.len());
}

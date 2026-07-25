//! Multithreading verification: two thread-tagged streams interleaved through a
//! single operator must produce per-thread-independent results (each thread uses
//! its own register bank), and a thread's results must not depend on whether
//! another thread is also running.

use std::cell::RefCell;
use std::collections::VecDeque;
use std::rc::Rc;

use bsv_runtime::{Fifo, Module, Simulation};
use elasticy::configs::{
    AccumulateConfig, Opcode, PrinterConfig, ReconfigurableComputeUnitConfig as Cu,
    ReconfigurableMetaUnitConfig as Mu, UnaryMapConfig,
};
use elasticy::groups::{ComputeDirect, ComputeDirectConfig};
use elasticy::operators::Accum;
use elasticy::params::{NUM_PORTS, NUM_THREADS};
use elasticy::types::{
    add_tile, ChannelMessage, ChannelMessageBody, ComputeType, Data, Data::Tile as DTile,
    GlobalPortID, StreamID, Tile,
};

fn gpid() -> GlobalPortID {
    GlobalPortID {
        sid: StreamID {
            id: 0,
            compute_type: ComputeType::CU,
        },
        pid: 0,
    }
}

/// Feeds a fixed list of messages into an output FIFO, respecting back-pressure.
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
}

/// Collects everything arriving on an input FIFO.
struct Sink {
    inp: Rc<Fifo<ChannelMessage>>,
    got: Rc<RefCell<Vec<ChannelMessage>>>,
}
impl Module for Sink {
    fn eval(&self) {
        if self.inp.not_empty() {
            self.got.borrow_mut().push(self.inp.first());
            self.inp.deq();
        }
    }
}

/// A rank-2 reduction of two tiles `[a, b]` tagged with `thread`: accumulate `a`
/// (stop token 0), then `b` (stop token 2 = rank) which triggers the emit.
fn rank2_stream(a: &Tile, b: &Tile, thread: usize) -> Vec<ChannelMessage> {
    vec![
        ChannelMessage::inner(DTile(a.clone()), 0, 0, 0, gpid()).with_thread(thread),
        ChannelMessage::inner(DTile(b.clone()), 2, 1, 0, gpid()).with_thread(thread),
    ]
}

fn run_accum(msgs: Vec<ChannelMessage>) -> Vec<ChannelMessage> {
    run_accum_ordered(msgs, false)
}

/// Drive a standalone `Accum` over `msgs`. When `reverse_modules` is set, the
/// modules are registered in the opposite order — the engine guarantees this
/// must not change results (including with the scheduler's interior-mutable
/// round-robin pointer).
fn run_accum_ordered(msgs: Vec<ChannelMessage>, reverse_modules: bool) -> Vec<ChannelMessage> {
    let mut sim = Simulation::new();
    let inp = sim.fifo::<ChannelMessage>();
    let out = sim.fifo::<ChannelMessage>();
    let acc = sim.reg_bank::<Option<Tile>, NUM_THREADS>(None);

    let accum = Rc::new(Accum::new(acc, inp.clone(), out.clone()));
    accum.reconfigure(Some(AccumulateConfig {
        opc: Opcode::AddBf16,
        rank: 2,
        init: 0,
        input_idx: 0,
        output_idx: 0,
    }));

    let n = msgs.len();
    let src = Rc::new(Source {
        pending: RefCell::new(msgs.into()),
        out: inp.clone(),
    });
    let got = Rc::new(RefCell::new(Vec::new()));
    let sink = Rc::new(Sink {
        inp: out.clone(),
        got: got.clone(),
    });

    if reverse_modules {
        sim.add_module(sink);
        sim.add_module(accum);
        sim.add_module(src);
    } else {
        sim.add_module(src);
        sim.add_module(accum);
        sim.add_module(sink);
    }

    // Generous budget: a few cycles of latency per message plus drain.
    sim.run((n as u64 + 4) * 4);
    let out = got.borrow().clone();
    out
}

fn tile_of(m: &ChannelMessage) -> &Tile {
    match &m.body {
        ChannelMessageBody::Inner((Data::Tile(t), _, _, _)) => t,
        other => panic!("unexpected output body: {other:?}"),
    }
}

#[test]
fn two_threads_accumulate_independently() {
    let a = Tile::from_scalar(1);
    let b = Tile::from_scalar(2);
    let c = Tile::from_scalar(3);
    let d = Tile::from_scalar(1);

    // Interleave thread 0 and thread 1 messages on one shared FIFO.
    let s0 = rank2_stream(&a, &b, 0);
    let s1 = rank2_stream(&c, &d, 1);
    let interleaved = vec![s0[0].clone(), s1[0].clone(), s0[1].clone(), s1[1].clone()];

    let out = run_accum(interleaved);

    let t0: Vec<_> = out.iter().filter(|m| m.thread == 0).collect();
    let t1: Vec<_> = out.iter().filter(|m| m.thread == 1).collect();
    assert_eq!(t0.len(), 1, "thread 0 emits exactly one reduction");
    assert_eq!(t1.len(), 1, "thread 1 emits exactly one reduction");

    // Each thread's emitted tile is its OWN independent reduction. If the banks
    // were shared, interleaving would mix a,c,b,d into one accumulator and these
    // would not hold.
    assert_eq!(tile_of(t0[0]), &add_tile(&a, &b));
    assert_eq!(tile_of(t1[0]), &add_tile(&c, &d));
}

#[test]
fn thread1_result_unaffected_by_thread0_traffic() {
    let a = Tile::from_scalar(1);
    let b = Tile::from_scalar(2);
    let c = Tile::from_scalar(3);
    let d = Tile::from_scalar(1);

    // Thread 1 alone.
    let alone = run_accum(rank2_stream(&c, &d, 1));
    let alone_t1: Vec<_> = alone.iter().filter(|m| m.thread == 1).collect();
    assert_eq!(alone_t1.len(), 1);

    // Thread 1 interleaved with thread 0.
    let s0 = rank2_stream(&a, &b, 0);
    let s1 = rank2_stream(&c, &d, 1);
    let mixed = run_accum(vec![
        s0[0].clone(),
        s1[0].clone(),
        s0[1].clone(),
        s1[1].clone(),
    ]);
    let mixed_t1: Vec<_> = mixed.iter().filter(|m| m.thread == 1).collect();
    assert_eq!(mixed_t1.len(), 1);

    assert_eq!(
        tile_of(alone_t1[0]),
        tile_of(mixed_t1[0]),
        "thread 1 output must be identical with or without thread 0 traffic"
    );
}

#[test]
fn module_order_independence_with_threads() {
    let a = Tile::from_scalar(1);
    let b = Tile::from_scalar(2);
    let c = Tile::from_scalar(3);
    let d = Tile::from_scalar(1);
    let s0 = rank2_stream(&a, &b, 0);
    let s1 = rank2_stream(&c, &d, 1);
    let interleaved = vec![s0[0].clone(), s1[0].clone(), s0[1].clone(), s1[1].clone()];

    let forward = run_accum_ordered(interleaved.clone(), false);
    let reverse = run_accum_ordered(interleaved, true);

    // Compare per-thread outputs (collection order may differ; per-thread
    // results must not).
    for thread in 0..NUM_THREADS {
        let f: Vec<_> = forward.iter().filter(|m| m.thread == thread).collect();
        let r: Vec<_> = reverse.iter().filter(|m| m.thread == thread).collect();
        assert_eq!(f.len(), r.len(), "thread {thread} output count stable");
        for (mf, mr) in f.iter().zip(r.iter()) {
            assert_eq!(tile_of(mf), tile_of(mr), "thread {thread} result stable");
        }
    }
}

/// A rank-2 reduction whose `n` tiles end with the emit-triggering element
/// (stop token 2), the last carrying the end token, all tagged `thread`.
fn group_stream(tiles: &[Tile], thread: usize, id: GlobalPortID) -> Vec<ChannelMessage> {
    let last = tiles.len() - 1;
    tiles
        .iter()
        .enumerate()
        .map(|(i, t)| {
            let st = if i == last { 2 } else { (i as u8).min(1) };
            let end = if i == last { 1 } else { 0 };
            ChannelMessage::data(DTile(t.clone()), st, end, 0, id).with_thread(thread)
        })
        .collect()
}

#[test]
fn two_threads_through_compute_direct_group() {
    let mut sim = Simulation::new();
    let group = ComputeDirect::build(&mut sim);

    let sid = StreamID {
        id: 7,
        compute_type: ComputeType::CU,
    };
    group.set_config(ComputeDirectConfig {
        id: sid,
        targets: [None; NUM_PORTS],
        cu1: Some(Cu::UnaryMap(UnaryMapConfig {
            opc: Opcode::Id,
            input_idx: 0,
            output_idx: 0,
        })),
        cu2: Some(Cu::Accum(AccumulateConfig {
            opc: Opcode::AddBf16,
            rank: 2,
            init: 0,
            input_idx: 0,
            output_idx: 0,
        })),
        mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
        placement: None,
        order_index: 0,
    });

    // Thread 0 reduces [1,2,3]; thread 1 reduces [3,1]. Interleaved on port 0.
    let gid = GlobalPortID { sid, pid: 0 };
    let t0 = [
        Tile::from_scalar(1),
        Tile::from_scalar(2),
        Tile::from_scalar(3),
    ];
    let t1 = [Tile::from_scalar(3), Tile::from_scalar(1)];
    let s0 = group_stream(&t0, 0, gid);
    let s1 = group_stream(&t1, 1, gid);
    let mut msgs = Vec::new();
    // Interleave, draining whichever still has elements.
    let mut i0 = s0.into_iter();
    let mut i1 = s1.into_iter();
    loop {
        let a = i0.next();
        let b = i1.next();
        if a.is_none() && b.is_none() {
            break;
        }
        msgs.extend(a);
        msgs.extend(b);
    }

    let src = Rc::new(Source {
        pending: RefCell::new(msgs.into()),
        out: group.recvs[0].clone(),
    });
    sim.add_module(src);

    let g = group.clone();
    // Need BOTH threads' end tokens printed before the group is done.
    let finished = sim.run_until(500, || g.is_done() && g.printer_log.borrow().len() >= 2);
    assert!(finished, "group should finish both threads");

    let log = group.printer_log.borrow();
    let got0: Vec<_> = log.iter().filter(|m| m.thread == 0).collect();
    let got1: Vec<_> = log.iter().filter(|m| m.thread == 1).collect();
    assert_eq!(got0.len(), 1, "thread 0 prints one reduction");
    assert_eq!(got1.len(), 1, "thread 1 prints one reduction");

    let exp0 = add_tile(&add_tile(&t0[0], &t0[1]), &t0[2]);
    let exp1 = add_tile(&t1[0], &t1[1]);
    assert_eq!(tile_of(got0[0]), &exp0, "thread 0 reduction independent");
    assert_eq!(tile_of(got1[0]), &exp1, "thread 1 reduction independent");
    assert!(
        group.is_done(),
        "is_done requires both started threads complete"
    );
}

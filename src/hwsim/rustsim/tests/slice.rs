//! Vertical-slice verification: `Accum` and `Broadcast` driven end-to-end on
//! the wire-free engine, checked against the BSV operators' documented
//! semantics (`src/SCU/Operators/Accum.bsv`, `Broadcast.bsv`,
//! `test/SCU/Operators/Accum.bsv`).

use std::cell::RefCell;
use std::collections::VecDeque;
use std::rc::Rc;

use bsv_runtime::{Fifo, Module, Simulation};
use elasticy::configs::{AccumulateConfig, BroadcastConfig, Opcode};
use elasticy::operators::{Accum, Broadcast};
use elasticy::params::NUM_PORTS;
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

#[test]
fn accum_reduces_until_rank_then_emits() {
    let mut sim = Simulation::new();
    let inp = sim.fifo::<ChannelMessage>();
    let out = sim.fifo::<ChannelMessage>();
    let acc = sim.reg_bank::<Option<Tile>, { elasticy::params::NUM_THREADS }>(None);

    let accum = Rc::new(Accum::new(acc, inp.clone(), out.clone()));
    accum.reconfigure(Some(AccumulateConfig {
        opc: Opcode::AddBf16,
        rank: 2,
        init: 0,
        input_idx: 0,
        output_idx: 0,
    }));

    // Mirror test/SCU/Operators/Accum.bsv: rank=2, tiles 1,2,3 then a final
    // tile 1 with stop token 2*rank+1=5 and end token 1.
    let t1 = Tile::from_scalar(1);
    let t2 = Tile::from_scalar(2);
    let t3 = Tile::from_scalar(3);
    let msgs = vec![
        ChannelMessage::inner(DTile(t1.clone()), 0, 0, 0, gpid()),
        ChannelMessage::inner(DTile(t2.clone()), 1, 0, 0, gpid()),
        ChannelMessage::inner(DTile(t3.clone()), 1, 0, 0, gpid()),
        ChannelMessage::inner(DTile(t1.clone()), 5, 1, 0, gpid()),
    ];
    let src = Rc::new(Source {
        pending: RefCell::new(msgs.into()),
        out: inp.clone(),
    });
    let got = Rc::new(RefCell::new(Vec::new()));
    let sink = Rc::new(Sink {
        inp: out.clone(),
        got: got.clone(),
    });

    sim.add_module(src);
    sim.add_module(accum);
    sim.add_module(sink);

    // Run until exactly one output is produced (or a generous cap).
    sim.run_until(100, || !got.borrow().is_empty());

    let got = got.borrow();
    assert_eq!(got.len(), 1, "expected exactly one accumulated output");
    match &got[0].body {
        ChannelMessageBody::Inner((Data::Tile(tile), st, end, _)) => {
            assert_eq!(*st, 3, "output stop token should be rank+1 = 3");
            assert_eq!(*end, 1, "end token preserved");
            // Same reduction BSV asserts: ((t1 + t2) + t3) + t1.
            let expected = add_tile(&add_tile(&add_tile(&t1, &t2), &t3), &t1);
            assert_eq!(*tile, expected, "accumulated value matches BSV reduction");
        }
        other => panic!("unexpected output body: {other:?}"),
    }
}

#[test]
fn broadcast_replicates_to_all_active_lanes() {
    let mut sim = Simulation::new();
    let inp = sim.fifo::<ChannelMessage>();
    let outs: Vec<Rc<Fifo<ChannelMessage>>> = (0..NUM_PORTS).map(|_| sim.fifo()).collect();

    let bc = Rc::new(Broadcast::new(inp.clone(), outs.clone()));
    bc.reconfigure(Some(BroadcastConfig {
        input_idx: 0,
        output_idx: [Some(0), Some(1), Some(2), Some(3)],
    }));

    let m = ChannelMessage::inner(DTile(Tile::from_scalar(1)), 0, 0, 0, gpid());
    let src = Rc::new(Source {
        pending: RefCell::new(vec![m.clone()].into()),
        out: inp.clone(),
    });
    sim.add_module(src);
    sim.add_module(bc);

    sim.run(10);

    for (i, o) in outs.iter().enumerate() {
        assert!(
            o.not_empty(),
            "output lane {i} should have received the element"
        );
        assert_eq!(o.first(), m, "lane {i} value matches input");
    }
    assert!(!inp.not_empty(), "input consumed exactly once");
}

#[test]
fn broadcast_is_all_or_nothing_under_backpressure() {
    // If one active lane is full, the input must not be consumed.
    let mut sim = Simulation::new();
    let inp = sim.fifo::<ChannelMessage>();
    let outs: Vec<Rc<Fifo<ChannelMessage>>> = (0..NUM_PORTS)
        .map(|_| sim.fifo_with_capacity::<ChannelMessage>(1))
        .collect();

    let bc = Rc::new(Broadcast::new(inp.clone(), outs.clone()));
    bc.reconfigure(Some(BroadcastConfig {
        input_idx: 0,
        output_idx: [Some(0), Some(1), None, None],
    }));
    sim.add_module(bc);

    // Pre-fill lane 1 so it is full; pre-load the input.
    let m = ChannelMessage::inner(DTile(Tile::from_scalar(1)), 0, 0, 0, gpid());
    outs[1].enq(m.clone());
    inp.enq(m.clone());
    // Commit those preloads.
    sim.run(0);
    use bsv_runtime::Commit;
    outs[1].commit();
    inp.commit();

    sim.run(3);
    // Lane 1 was full -> nothing should have been consumed/forwarded.
    assert!(inp.not_empty(), "input retained while a lane is full");
}

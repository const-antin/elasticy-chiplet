//! Verifies the `Reconfigurable_COMPUTE_DIRECT` group end-to-end on the
//! wire-free engine: ingress (`Tag_Data`->`Tag_Inner`), a UnaryMap stage, an
//! Accum stage, and a Printer meta stage, with completion detection.

use std::cell::RefCell;
use std::collections::VecDeque;
use std::rc::Rc;

use bsv_runtime::{Fifo, Module, Simulation};
use elasticy::configs::{
    AccumulateConfig, Opcode, PrinterConfig, ReconfigurableComputeUnitConfig as Cu,
    ReconfigurableMetaUnitConfig as Mu, UnaryMapConfig,
};
use elasticy::groups::{ComputeDirect, ComputeDirectConfig};
use elasticy::params::NUM_PORTS;
use elasticy::types::{
    ChannelMessage, ChannelMessageBody, ComputeType, Data, GlobalPortID, StreamID, Tile,
};

fn gid(sid: StreamID) -> GlobalPortID {
    GlobalPortID { sid, pid: 0 }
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
}

#[test]
fn compute_direct_unary_accum_print_pipeline() {
    let mut sim = Simulation::new();
    let group = ComputeDirect::build(&mut sim);

    let sid = StreamID {
        id: 7,
        compute_type: ComputeType::CU,
    };
    group.set_config(ComputeDirectConfig {
        id: sid,
        targets: [None; NUM_PORTS],
        // Stage 1: identity map on port 0.
        cu1: Some(Cu::UnaryMap(UnaryMapConfig {
            opc: Opcode::Id,
            input_idx: 0,
            output_idx: 0,
        })),
        // Stage 2: accumulate until stop token >= rank (2).
        cu2: Some(Cu::Accum(AccumulateConfig {
            opc: Opcode::AddBf16,
            rank: 2,
            init: 0,
            input_idx: 0,
            output_idx: 0,
        })),
        // Stage 3: print (record) the results on port 0.
        mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
        placement: None,
        order_index: 0,
    });

    // Feed Tag_Data on port 0 (mirrors the Accum slice scenario).
    let t1 = Tile::from_scalar(1);
    let t2 = Tile::from_scalar(2);
    let t3 = Tile::from_scalar(3);
    let msgs = vec![
        ChannelMessage::data(Data::Tile(t1.clone()), 0, 0, 0, gid(sid)),
        ChannelMessage::data(Data::Tile(t2.clone()), 1, 0, 0, gid(sid)),
        ChannelMessage::data(Data::Tile(t3.clone()), 1, 0, 0, gid(sid)),
        ChannelMessage::data(Data::Tile(t1.clone()), 5, 1, 0, gid(sid)),
    ];
    let src = Rc::new(Source {
        pending: RefCell::new(msgs.into()),
        out: group.recvs[0].clone(),
    });
    sim.add_module(src);

    // Run until the group reports done (with a generous cap).
    let g = group.clone();
    let finished = sim.run_until(500, || g.is_done() && !g.printer_log.borrow().is_empty());
    assert!(finished, "group should finish");

    let log = group.printer_log.borrow();
    assert_eq!(log.len(), 1, "exactly one accumulated element printed");
    match &log[0].body {
        ChannelMessageBody::Inner((Data::Tile(_), st, end, _)) => {
            assert_eq!(*st, 3, "stop token rank+1");
            assert_eq!(*end, 1, "end token preserved through the pipeline");
        }
        other => panic!("unexpected printed body: {other:?}"),
    }
    assert!(
        group.is_done(),
        "all three stages report end-token dequeued"
    );
}

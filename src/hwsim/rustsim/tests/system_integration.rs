//! Cross-subsystem integration: an output handshake resolves its target's
//! physical location via a real round trip through the scheduler and mesh
//! (request -> scheduler relay -> target's input handshake -> response),
//! then ships the data through the interconnect mesh, which delivers it to
//! the resolved node. Exercises Handshake + Scheduler + Interconnect
//! composed on the wire-free engine, without the full `Fabric` (whose own
//! per-node `Uplink`/`Demux` wiring is exercised separately by `fabric.rs`'s
//! tests) — this test wires the same pieces by hand to keep the composition
//! visible end-to-end.

use std::cell::RefCell;
use std::rc::Rc;

use bsv_runtime::{Commit, Fifo, Module, Simulation};
use elasticy::configs::SchedulableConfig;
use elasticy::handshake::{InputHandshake, OutputHandshake};
use elasticy::interconnect::{Mesh, Packet};
use elasticy::scheduler::SchedulerCore;
use elasticy::types::{
    ChannelMessage, ChannelMessageBody, ComputeType, Data, GlobalPortID, Grid, Location, StreamID,
    Tile,
};

/// Minimal `SchedulableConfig` for this test: a single stream with a fixed,
/// pre-known placement (matches a compute group whose location the compiler
/// already assigned).
#[derive(Clone)]
struct FixedPlacement {
    sid: StreamID,
    loc: Location,
}
impl SchedulableConfig for FixedPlacement {
    fn stream_id(&self) -> StreamID {
        self.sid
    }
    fn placement(&self) -> Option<Location> {
        Some(self.loc)
    }
    fn order_index(&self) -> u8 {
        0
    }
    fn to_fragments(&self) -> Vec<u16> {
        vec![self.sid.id as u16]
    }
}

/// Drains a `Fifo<Packet>` into the mesh's injection point at whichever node
/// the packet's own `target` says (mirrors `fabric::SchedulerInjector`/
/// `Uplink`, inlined here since this test wires things by hand instead of
/// going through a full `Fabric`).
struct Injector {
    src: Rc<Fifo<Packet>>,
    mesh: Rc<Mesh>,
}
impl Module for Injector {
    fn eval(&self) {
        if !self.src.not_empty() {
            return;
        }
        let pkt = self.src.first();
        let node = self
            .mesh
            .node_index(pkt.target.x as usize, pkt.target.y as usize);
        let lane = self.mesh.inject_toward(node, pkt.target);
        if lane.not_full() {
            lane.enq(pkt);
            self.src.deq();
        }
    }
}

/// Drains a node's deliveries unconditionally into a `Fifo<Packet>` (mirrors
/// `fabric::SchedulerIngress`'s simple case, inlined here).
struct Mover {
    deliver: Rc<Fifo<Packet>>,
    dst: Rc<Fifo<Packet>>,
}
impl Module for Mover {
    fn eval(&self) {
        if self.deliver.not_empty() && self.dst.not_full() {
            self.dst.enq(self.deliver.first());
            self.deliver.deq();
        }
    }
}

/// Drains only `Request`-bodied deliveries into a `Fifo<Packet>`, leaving
/// anything else (the eventual resolved `Data` packet) sitting in `deliver`
/// for the test itself to observe (mirrors `fabric::Demux`'s branching,
/// inlined here).
struct RequestDemux {
    deliver: Rc<Fifo<Packet>>,
    requests: Rc<Fifo<Packet>>,
}
impl Module for RequestDemux {
    fn eval(&self) {
        if !self.deliver.not_empty() {
            return;
        }
        let pkt = self.deliver.first();
        if matches!(pkt.msg.body, ChannelMessageBody::Request { .. }) && self.requests.not_full() {
            self.requests.enq(pkt);
            self.deliver.deq();
        }
    }
}

#[test]
fn handshake_scheduler_interconnect_deliver_packet() {
    let mut sim = Simulation::new();

    let target_sid = StreamID {
        id: 5,
        compute_type: ComputeType::PMU,
    };
    let target = GlobalPortID {
        sid: target_sid,
        pid: 0,
    };
    let target_loc = Location { x: 3, y: 2 };
    let requester_loc = Location { x: 1, y: 1 };

    // Scheduler: a compiler-assigned config places `target_sid` at
    // `target_loc`; the output handshake's request only resolves once the
    // scheduler has actually dispatched it there.
    let scheduler = SchedulerCore::build(&mut sim, Grid::new(4, 4));
    scheduler.write_config(
        FixedPlacement {
            sid: target_sid,
            loc: target_loc,
        },
        true,
    );
    scheduler.start();

    let mesh = Mesh::build(&mut sim, 4, 4);
    let node0 = mesh.node_index(0, 0);
    let target_node = mesh.node_index(target_loc.x as usize, target_loc.y as usize);
    let requester_node = mesh.node_index(requester_loc.x as usize, requester_loc.y as usize);

    // Output handshake feeding the mesh. Uses a non-zero local port index
    // (distinct from the target's own port 0) to exercise that the response
    // demux routes by the requester's own port, not the target's.
    let requester_pid = 2u32;
    let rcv = sim.fifo::<ChannelMessage>();
    let outbox = sim.fifo::<Packet>();
    let from_scheduler = sim.fifo::<Packet>();
    let oh = Rc::new(OutputHandshake::new(
        requester_loc,
        requester_pid,
        rcv.clone(),
        outbox.clone(),
        from_scheduler.clone(),
    ));
    sim.add_module(oh);
    sim.add_module(Rc::new(Injector {
        src: outbox.clone(),
        mesh: mesh.clone(),
    }));
    // The `Response` this `Mover` is meant to carry always lands on the
    // reserved control lane (`vc_of` routes `Request`/`Response` there
    // regardless of pid — see `Mesh::deliver_ctrl`), not a per-port data VC.
    sim.add_module(Rc::new(Mover {
        deliver: mesh.deliver_ctrl(requester_node),
        dst: from_scheduler.clone(),
    }));

    // Scheduler ingress/egress at (0,0).
    sim.add_module(Rc::new(RequestDemux {
        deliver: mesh.deliver_ctrl(node0),
        requests: scheduler.requests.clone(),
    }));
    sim.add_module(Rc::new(Injector {
        src: scheduler.relay_out.clone(),
        mesh: mesh.clone(),
    }));

    // The target resource's own input handshake, answering the relayed
    // request directly back to the requester.
    let ih_requests = sim.fifo::<Packet>();
    let ih_outbox = sim.fifo::<Packet>();
    let shared_id = Rc::new(RefCell::new(Some(target_sid)));
    let ih = Rc::new(InputHandshake::new(
        target_loc,
        0,
        shared_id,
        ih_requests.clone(),
        ih_outbox.clone(),
    ));
    sim.add_module(ih);
    sim.add_module(Rc::new(RequestDemux {
        deliver: mesh.deliver_ctrl(target_node),
        requests: ih_requests.clone(),
    }));
    sim.add_module(Rc::new(Injector {
        src: ih_outbox.clone(),
        mesh: mesh.clone(),
    }));

    // Present data to the handshake.
    rcv.enq(ChannelMessage::data(
        Data::Tile(Tile::from_scalar(1)),
        0,
        1,
        0,
        target,
    ));
    rcv.commit();

    let m = mesh.clone();
    // The relayed `Request` transits the control lane (`deliver_ctrl`), not
    // this per-port data VC, so this buffer only ever carries the resolved
    // `Data` packet -- no race to poll around.
    let target_deliver = m.deliver_vcs(target_node)[0].clone();
    let ok = sim.run_until(200, || {
        target_deliver.not_empty()
            && matches!(target_deliver.first().msg.body, ChannelMessageBody::Data(_))
    });

    assert!(
        ok,
        "packet should be resolved (via a real scheduler relay), routed, and delivered"
    );
    let delivered = mesh.deliver_vcs(target_node)[0].first();
    assert_eq!(
        delivered.target, target_loc,
        "delivered at the scheduler-resolved physical location"
    );
    assert!(
        matches!(delivered.msg.body, ChannelMessageBody::Data(_)),
        "what's left sitting at the target is the actual resolved data, not the (already-drained) relayed request"
    );
}

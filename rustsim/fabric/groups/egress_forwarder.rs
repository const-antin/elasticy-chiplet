//! `mkReconfigurableEgressForwarder` (`src/SCU/Groups/Reconfigurable_EGRESS.bsv`).
//!
//! The cross-chip egress tile: a lean, **static / handshake-free** forwarder.
//! Unlike a normal group it has *no* [`super::super::handshake::OutputHandshake`] on
//! its output -- it re-addresses each incoming `Tag_Data` to a **fixed**
//! `(GlobalPortID, Location)` (the ingress tile on the neighbour chip, known at
//! config-build time) and drops it straight onto the credit-less link toward
//! that location.
//!
//! Why static: the destination ingress lives on a *different* chip, so the
//! egress's own (on-chip) scheduler could never resolve it via a handshake --
//! the request would park forever. Forwarding to a fixed location sidesteps the
//! only handshake that would ever need to cross a chip boundary, which is
//! exactly what makes the credit-less boundary deadlock-free.
//!
//! The egress *input* side is ordinary: it shares the PMU scheduler pool (so a
//! local source resolves it by handshake), receives its config as a fragment
//! burst on port 0, and answers resolution requests via an
//! [`super::super::handshake::InputHandshake`] (wired by
//! [`super::super::multichip::MultiChipSystem`]).

use super::super::configs::{
    frag_tags, FragReader, FragWriter, FragmentCodec, ReconfigurableAnyConfig, SchedulableConfig,
};
use crate::frag_struct;
use super::super::groups::adapters::{FragmentReassembler, Layer};
use super::super::interconnect::Packet;
use super::super::params::NUM_PORTS;
use super::super::types::{
    ChannelMessage, ChannelMessageBody, GlobalPortID, Location, OrderIndex, StreamID,
};
use bsv_runtime::{Fifo, Module, Reg, Simulation};
use std::cell::RefCell;
use std::rc::Rc;

/// A fixed forwarding target: the ingress tile's port identity plus its
/// absolute physical [`Location`] on the neighbour chip.
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize)]
pub struct EgressTarget {
    pub gpid: GlobalPortID,
    pub loc: Location,
}
frag_struct!(EgressTarget { gpid, loc });

#[derive(Clone, Debug, serde::Serialize)]
pub struct EgressForwarderConfig {
    pub id: StreamID,
    /// Per input port, the fixed cross-chip destination to re-address to (the
    /// ingress tile on the neighbour chip).
    pub targets: [Option<EgressTarget>; NUM_PORTS],
    /// Per input port, the **onward** target the receiving ingress should
    /// forward this stream to (the consumer / next local egress). Emitted once
    /// per stream as a [`ChannelMessageBody::StreamTarget`] header ahead of the
    /// data, so the ingress learns its onward *location* with no scheduler
    /// round trip on the data path (it still handshakes for target *readiness*
    /// — see [`super::super::multichip::MultiChipSystem::place_ingress`]). `None` on a
    /// port means "no header" — the legacy behaviour where the ingress resolves
    /// both location and readiness via its own handshake.
    pub forward_target: [Option<EgressTarget>; NUM_PORTS],
    pub placement: Option<Location>,
    pub order_index: OrderIndex,
}

impl SchedulableConfig for EgressForwarderConfig {
    fn stream_id(&self) -> StreamID {
        self.id
    }
    fn placement(&self) -> Option<Location> {
        self.placement
    }
    fn order_index(&self) -> OrderIndex {
        self.order_index
    }
    fn to_fragments(&self) -> Vec<u16> {
        let mut w = FragWriter::new();
        w.write_u16(frag_tags::EGRESS_FORWARDER);
        self.encode(&mut w);
        w.into_vec()
    }
}
frag_struct!(EgressForwarderConfig {
    id,
    targets,
    forward_target,
    placement,
    order_index
});

pub struct EgressForwarder {
    /// Physical input ports (fed by the node's `Demux`, like any group).
    pub recvs: Layer,
    /// Physically-targeted, re-addressed packets ready to inject onto the
    /// mesh at the egress's own node (drained by an injector wired by
    /// [`super::super::multichip::MultiChipSystem`]).
    pub outbox: Rc<Fifo<Packet>>,
    /// Shared "currently configured StreamID" (also handed to the port
    /// `InputHandshake`s so they answer for this stream).
    pub id: Rc<RefCell<Option<StreamID>>>,
    targets: Rc<RefCell<[Option<EgressTarget>; NUM_PORTS]>>,
    /// Per port, the onward target to announce to the ingress via a
    /// `StreamTarget` header (see [`EgressForwarderConfig::forward_target`]).
    forward_target: Rc<RefCell<[Option<EgressTarget>; NUM_PORTS]>>,
    /// Per port, whether this stream's `StreamTarget` header has been emitted
    /// yet (one header per stream, ahead of the data). Reset on reconfigure.
    header_sent: RefCell<[bool; NUM_PORTS]>,
    reassembler: FragmentReassembler,
    end_seen: Rc<Reg<bool>>,
    started: RefCell<bool>,
}

impl EgressForwarder {
    pub fn build(sim: &mut Simulation) -> Rc<EgressForwarder> {
        // Sized to absorb reconvergent-join skew, not the credit window --
        // see `params::GROUP_SKEW_DEPTH` (the mesh-side ingress is separate).
        let skew = crate::compiler::elasticy::params::group_skew_depth();
        let recvs: Layer = (0..NUM_PORTS)
            .map(|_| sim.fifo_with_capacity::<ChannelMessage>(skew))
            .collect();
        let fwd = Rc::new(EgressForwarder {
            recvs,
            outbox: sim.fifo::<Packet>(),
            id: Rc::new(RefCell::new(None)),
            targets: Rc::new(RefCell::new([None; NUM_PORTS])),
            forward_target: Rc::new(RefCell::new([None; NUM_PORTS])),
            header_sent: RefCell::new([false; NUM_PORTS]),
            reassembler: FragmentReassembler::default(),
            end_seen: sim.reg(false),
            started: RefCell::new(false),
        });
        sim.add_module(fwd.clone());
        fwd
    }

    pub fn set_config(&self, cfg: EgressForwarderConfig) {
        *self.id.borrow_mut() = Some(cfg.id);
        *self.targets.borrow_mut() = cfg.targets;
        *self.forward_target.borrow_mut() = cfg.forward_target;
        *self.header_sent.borrow_mut() = [false; NUM_PORTS];
        self.end_seen.force(false);
        *self.started.borrow_mut() = false;
    }

    /// Vacuously done until configured; then done once the stream's end token
    /// has been forwarded.
    pub fn is_done(&self) -> bool {
        if self.id.borrow().is_none() {
            return true;
        }
        *self.started.borrow() && self.end_seen.read()
    }
}

impl Module for EgressForwarder {
    fn eval(&self) {
        let id = *self.id.borrow();
        let targets = *self.targets.borrow();
        let forward_target = *self.forward_target.borrow();
        // The single shared `outbox` accepts at most one enqueue per cycle
        // (FIFO staged-write contract), so at most one port may emit a header
        // or forward a datum per cycle.
        let mut outbox_used = false;
        for i in 0..self.recvs.len() {
            let src = &self.recvs[i];
            if !src.not_empty() {
                continue;
            }
            let msg = src.first();

            // Config-fragment intercept on port 0 (same convention as a
            // group's `Ingress`).
            if i == 0 {
                if let ChannelMessageBody::ConfigFragment {
                    idx,
                    total,
                    payload,
                } = &msg.body
                {
                    if let Some(complete) = self.reassembler.feed(*idx, *total, *payload) {
                        let cfg = ReconfigurableAnyConfig::decode(&mut FragReader::new(&complete));
                        if let ReconfigurableAnyConfig::EgressForwarder(c) = cfg {
                            self.set_config(c);
                        }
                    }
                    src.deq();
                    continue;
                }
            }

            let triple = match &msg.body {
                ChannelMessageBody::Data(t) | ChannelMessageBody::Inner(t) => Some(t.clone()),
                _ => None,
            };
            let for_us = matches!(id, Some(sid) if msg.id.sid == sid);
            match (triple, for_us, targets[i]) {
                (Some(t), true, Some(tgt)) => {
                    if outbox_used || !self.outbox.not_full() {
                        continue; // backpressure / slot already used: leave it queued
                    }
                    // Emit the onward-target header once, ahead of the data, so
                    // the ingress learns its onward location with no scheduler
                    // round trip on the data path (it still gates on readiness).
                    if let Some(ftgt) = forward_target[i] {
                        if !self.header_sent.borrow()[i] {
                            self.outbox.enq(Packet {
                                msg: ChannelMessage {
                                    body: ChannelMessageBody::StreamTarget {
                                        gpid: ftgt.gpid,
                                        loc: ftgt.loc,
                                    },
                                    id: tgt.gpid,
                                    thread: msg.thread,
                                },
                                target: tgt.loc,
                            src: None, });
                            self.header_sent.borrow_mut()[i] = true;
                            outbox_used = true;
                            continue; // forward the data on a later cycle
                        }
                    }
                    if t.2 == 1 {
                        self.end_seen.write(true);
                    }
                    // Static re-address onto the credit-less link.
                    self.outbox.enq(Packet {
                        msg: ChannelMessage {
                            body: ChannelMessageBody::Data(t),
                            id: tgt.gpid,
                            thread: msg.thread,
                        },
                        target: tgt.loc,
                    src: None, });
                    src.deq();
                    outbox_used = true;
                    *self.started.borrow_mut() = true;
                }
                // Data for us but no target on this port, or foreign traffic:
                // drain so it can't head-of-line block the port.
                (Some(_), _, _) => {
                    src.deq();
                }
                _ => {}
            }
        }
    }
    fn name(&self) -> &str {
        "EgressForwarder"
    }
}

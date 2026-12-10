//! Connection-setup protocol (`src/Handshake/`), one instance per group port.
//!
//! An egress port's logical target ([`GlobalPortID`]) is known (every
//! `Egress` already stamps outgoing messages with it), but not its physical
//! [`Location`] — and *when* that target becomes physically live is
//! genuinely dynamic (scheduler ready-queue/order-index contention), even
//! though *where* it will eventually land is fixed at config-build time.
//! [`OutputHandshake`] resolves this at runtime by asking the scheduler:
//!
//!   no cached `Location` for this target -> emit a `Request` packet to the
//!   scheduler (`Location{0,0}`) -> wait for a matching `Response` -> cache
//!   the resolved `Location` and tag all matching sends with it.
//!
//! [`InputHandshake`] answers a relayed `Request` addressed to its own
//! current `GlobalPortID` (derived from the group's shared `StreamID` plus
//! this port's own index) with its `Location`, sent directly back to the
//! request's `requester`. A request for a `GlobalPortID` this port isn't
//! (yet) configured for is left parked at the head of `requests_in` and
//! re-checked every cycle — exactly BSV's `HandshakeInput`'s request-caching
//! behaviour, without needing a separate cache slot, since this Rust port's
//! `Fifo` already supports peeking without dequeuing.
//!
//! A `Request`'s `.id` names the *target* being resolved, not the asker —
//! so `requester_pid` (the asking [`OutputHandshake`]'s own local egress
//! index) rides along separately and is echoed back unchanged in the
//! `Response`, letting the requester's node demux the reply to the correct
//! port even when that port's index differs from the target's
//! `GlobalPortID.pid` (e.g. egress port 2 resolving target port 0).

use super::interconnect::Packet;
use super::params::NUM_PORTS;
use super::types::{ChannelMessage, ChannelMessageBody, GlobalPortID, Location, StreamID};
use bsv_runtime::{Fifo, Module};
use std::cell::RefCell;
use std::collections::HashMap;
use std::rc::Rc;

/// `mkOutputHandshake`, one per group egress port.
pub struct OutputHandshake {
    my_loc: Location,
    /// Where resolution `Request`s are addressed: the scheduler corner. On a
    /// single-chip fabric this is `(0,0)`; in a multi-chip system it is the
    /// requester's **own chip corner** (`chip_of(my_loc)`), so control
    /// traffic never crosses a chip boundary (the BSV protocol keeps all
    /// handshakes on-chip; only credit-less data crosses).
    sched_corner: Location,
    /// This port's own local egress index — distinct from any target's
    /// `GlobalPortID.pid`. Carried out in `Request.requester_pid` and echoed
    /// back in the matching `Response`, so the node's `Demux` can route the
    /// reply to *this* port specifically, rather than to whichever port
    /// happens to share an index with the target being resolved.
    pid: u32,
    /// The target this port is currently waiting on a `Response` for, if any.
    pending: RefCell<Option<GlobalPortID>>,
    /// Targets resolved so far this run; never evicted (matches the pre-port
    /// `OutputRouter` this replaces — stale entries are harmless since a
    /// `GlobalPortID` always resolves to the same `Location` once mapped).
    /// An [`Rc`] so a cross-chip ingress node can *share* one cache across all
    /// its forward-port handshakes and have the node's [`crate::compiler::fabric::Demux`]
    /// pre-seed it from a [`ChannelMessageBody::StreamTarget`] header (see
    /// [`ReadinessState`]); an ordinary port just owns a private one.
    cache: Rc<RefCell<HashMap<GlobalPortID, Location>>>,
    /// `Some` on a **cross-chip ingress** forward port: this port takes its
    /// target `Location` from the header-seeded `cache` (never from a `Request`
    /// round trip — that decoupling is what removes the head-of-line block on
    /// the cross-chip stream), but *still* issues a resolution `Request` used
    /// purely as a **readiness gate**: it proves the target is configured/live
    /// before any data is forwarded to it, and promotes a not-yet-ready target
    /// config in the scheduler (`SchedulerCore`'s promote-on-request). `None`
    /// on an ordinary port, which resolves both location and readiness together
    /// from the `Request`/`Response` as before.
    readiness: Option<ReadinessState>,
    /// Virtually-targeted data in (this port's slice of a group's `Egress`
    /// output — already tagged with the logical target's `GlobalPortID`).
    pub rcv: Rc<Fifo<ChannelMessage>>,
    /// Physically-targeted data and resolution `Request`s out, drained by a
    /// per-node [`crate::fabric`]`::Uplink` into the mesh.
    pub outbox: Rc<Fifo<Packet>>,
    /// `Response`s routed back to this port by the node's `Demux`.
    pub from_scheduler: Rc<Fifo<Packet>>,
}

/// Per-port readiness-gate state for a cross-chip ingress forward port. The
/// target `GlobalPortID` is read *from the group's own config* (`targets[pid]`)
/// rather than inferred from arriving data, so the resolution `Request` can be
/// issued proactively the instant the group is configured — overlapping
/// readiness resolution with the cross-chip data latency instead of stalling
/// first-data behind it.
pub struct ReadinessState {
    /// The group's shared per-port target table (same `Rc` the `Egress` stamps
    /// with); `targets[pid]` is this port's current onward target.
    targets: Rc<RefCell<[Option<GlobalPortID>; NUM_PORTS]>>,
    /// The target a `Request` has been issued for (and is awaited / satisfied).
    /// Diverging from `targets[pid]` (a reconfigure) re-arms the gate.
    requested: RefCell<Option<GlobalPortID>>,
    /// Set once the matching readiness `Response` has returned: the target is
    /// live and data may be forwarded to it.
    ready: RefCell<bool>,
}

impl OutputHandshake {
    /// Single-chip constructor: `Request`s go to `(0,0)`.
    pub fn new(
        my_loc: Location,
        pid: u32,
        rcv: Rc<Fifo<ChannelMessage>>,
        outbox: Rc<Fifo<Packet>>,
        from_scheduler: Rc<Fifo<Packet>>,
    ) -> Self {
        Self::with_corner(
            my_loc,
            Location { x: 0, y: 0 },
            pid,
            rcv,
            outbox,
            from_scheduler,
        )
    }

    /// Multi-chip constructor: `Request`s go to `sched_corner` (this port's
    /// own chip corner), keeping the handshake on-chip.
    pub fn with_corner(
        my_loc: Location,
        sched_corner: Location,
        pid: u32,
        rcv: Rc<Fifo<ChannelMessage>>,
        outbox: Rc<Fifo<Packet>>,
        from_scheduler: Rc<Fifo<Packet>>,
    ) -> Self {
        OutputHandshake {
            my_loc,
            sched_corner,
            pid,
            pending: RefCell::new(None),
            cache: Rc::new(RefCell::new(HashMap::new())),
            readiness: None,
            rcv,
            outbox,
            from_scheduler,
        }
    }

    /// Cross-chip **ingress** constructor: takes its target `Location` from a
    /// shared `cache` pre-seeded by the ingress node's [`crate::compiler::fabric::Demux`]
    /// from a [`ChannelMessageBody::StreamTarget`] header (so location never
    /// rides a `Request` round trip — the head-of-line-block fix), but still
    /// issues a resolution `Request` to `sched_corner` as a **readiness gate**:
    /// the `Request` promotes the target's config and its `Response` proves the
    /// target is live before any data is forwarded. `targets` is the group's
    /// per-port target table, so the `Request` can be issued proactively at
    /// config time (see [`ReadinessState`]).
    #[allow(clippy::too_many_arguments)]
    pub fn readiness_gated(
        my_loc: Location,
        sched_corner: Location,
        pid: u32,
        rcv: Rc<Fifo<ChannelMessage>>,
        outbox: Rc<Fifo<Packet>>,
        from_scheduler: Rc<Fifo<Packet>>,
        cache: Rc<RefCell<HashMap<GlobalPortID, Location>>>,
        targets: Rc<RefCell<[Option<GlobalPortID>; NUM_PORTS]>>,
    ) -> Self {
        OutputHandshake {
            my_loc,
            sched_corner,
            pid,
            pending: RefCell::new(None),
            cache,
            readiness: Some(ReadinessState {
                targets,
                requested: RefCell::new(None),
                ready: RefCell::new(false),
            }),
            rcv,
            outbox,
            from_scheduler,
        }
    }
}

impl OutputHandshake {
    /// Ordinary port: resolve the target's `Location` via a `Request`/`Response`
    /// round trip (location *and* readiness come together), caching the result.
    fn eval_dynamic(&self) {
        let pending = *self.pending.borrow();
        if let Some(target) = pending {
            if self.from_scheduler.not_empty() {
                let pkt = self.from_scheduler.first();
                if pkt.msg.id == target {
                    if let ChannelMessageBody::Response { loc, .. } = pkt.msg.body {
                        self.cache.borrow_mut().insert(target, loc);
                    }
                    *self.pending.borrow_mut() = None;
                }
                self.from_scheduler.deq();
            }
            return;
        }
        if !self.rcv.not_empty() {
            return;
        }
        let target = self.rcv.first().id;
        if let Some(&loc) = self.cache.borrow().get(&target) {
            if self.outbox.not_full() {
                self.outbox.enq(Packet {
                    msg: self.rcv.first(),
                    target: loc,
                src: None, });
                self.rcv.deq();
            }
            return;
        }
        if self.outbox.not_full() {
            self.outbox.enq(Packet {
                msg: ChannelMessage {
                    body: ChannelMessageBody::Request {
                        requester: self.my_loc,
                        requester_pid: self.pid,
                    },
                    id: target,
                    thread: 0,
                },
                target: self.sched_corner,
            src: None, });
            *self.pending.borrow_mut() = Some(target);
        }
    }

    /// Cross-chip ingress forward port: location comes from the header-seeded
    /// `cache`, but a resolution `Request` is still issued (proactively, from
    /// the group's `targets`) purely as a readiness gate — no data is forwarded
    /// until the target's `Response` confirms it is live.
    fn eval_readiness_gated(&self, r: &ReadinessState) {
        // (1) Proactive readiness Request, keyed off the group's own config so
        // it fires the moment the ingress is configured (before data arrives).
        // A reconfigure (target changes) re-arms the gate for the new target.
        let my_target = r.targets.borrow()[self.pid as usize];
        if my_target != *r.requested.borrow() {
            *r.requested.borrow_mut() = None;
            *r.ready.borrow_mut() = false;
        }
        if let Some(target) = my_target {
            if r.requested.borrow().is_none() && self.outbox.not_full() {
                self.outbox.enq(Packet {
                    msg: ChannelMessage {
                        body: ChannelMessageBody::Request {
                            requester: self.my_loc,
                            requester_pid: self.pid,
                        },
                        id: target,
                        thread: 0,
                    },
                    target: self.sched_corner,
                src: None, });
                *r.requested.borrow_mut() = Some(target);
            }
        }

        // (2) Consume the readiness Response. Its location is ignored — the
        // header-seeded cache is authoritative for addressing; the Response's
        // arrival is used only to mark the target live.
        if !*r.ready.borrow() && self.from_scheduler.not_empty() {
            let pkt = self.from_scheduler.first();
            if Some(pkt.msg.id) == *r.requested.borrow() {
                *r.ready.borrow_mut() = true;
            }
            self.from_scheduler.deq();
        }

        // (3) Forward only once the target is confirmed live AND its location
        // has been seeded by the StreamTarget header. Otherwise hold (peek).
        if !*r.ready.borrow() || !self.rcv.not_empty() {
            return;
        }
        let target = self.rcv.first().id;
        if let Some(&loc) = self.cache.borrow().get(&target) {
            if self.outbox.not_full() {
                self.outbox.enq(Packet {
                    msg: self.rcv.first(),
                    target: loc,
                src: None, });
                self.rcv.deq();
            }
        }
    }
}

impl Module for OutputHandshake {
    fn eval(&self) {
        match &self.readiness {
            Some(r) => self.eval_readiness_gated(r),
            None => self.eval_dynamic(),
        }
    }
    fn name(&self) -> &str {
        "OutputHandshake"
    }
}

/// `mkInputHandshake`, one per group ingress port.
pub struct InputHandshake {
    my_loc: Location,
    pid: u32,
    /// The group's shared "what `StreamID` am I configured as right now"
    /// state (the same `Rc<RefCell<_>>` passed to `Ingress`/`Egress`) — this
    /// port's current identity is `GlobalPortID { sid, pid: self.pid }`,
    /// derived on the fly rather than tracked by a separate `reconfigure`
    /// call, so it's always in sync with what `Ingress` is actually doing.
    shared_id: Rc<RefCell<Option<StreamID>>>,
    /// Relayed `Request`s routed to this port by the node's `Demux`.
    pub requests_in: Rc<Fifo<Packet>>,
    /// `Response`s out, drained by a per-node `Uplink` into the mesh.
    pub outbox: Rc<Fifo<Packet>>,
}

impl InputHandshake {
    pub fn new(
        my_loc: Location,
        pid: u32,
        shared_id: Rc<RefCell<Option<StreamID>>>,
        requests_in: Rc<Fifo<Packet>>,
        outbox: Rc<Fifo<Packet>>,
    ) -> Self {
        InputHandshake {
            my_loc,
            pid,
            shared_id,
            requests_in,
            outbox,
        }
    }
}

impl Module for InputHandshake {
    fn eval(&self) {
        if !self.requests_in.not_empty() || !self.outbox.not_full() {
            return;
        }
        let pkt = self.requests_in.first();
        let active = self
            .shared_id
            .borrow()
            .map(|sid| GlobalPortID { sid, pid: self.pid });
        let (requester, requester_pid) = match pkt.msg.body {
            ChannelMessageBody::Request {
                requester,
                requester_pid,
            } if Some(pkt.msg.id) == active => (requester, requester_pid),
            // Not a request, or not (yet) configured for this id: leave it
            // parked at the head of the queue and re-check next cycle.
            _ => return,
        };
        self.outbox.enq(Packet {
            msg: ChannelMessage {
                body: ChannelMessageBody::Response {
                    loc: self.my_loc,
                    requester_pid,
                },
                id: pkt.msg.id,
                thread: 0,
            },
            target: requester,
        src: None, });
        self.requests_in.deq();
    }
    fn name(&self) -> &str {
        "InputHandshake"
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::elasticy::types::{ChannelMessage, ComputeType, Data, StreamID, Tile};
    use bsv_runtime::{Commit, Simulation};

    fn gid(pid: u32) -> GlobalPortID {
        GlobalPortID {
            sid: StreamID {
                id: 1,
                compute_type: ComputeType::CU,
            },
            pid,
        }
    }

    #[test]
    fn output_requests_then_forwards_with_physical_target() {
        let mut sim = Simulation::new();
        let rcv = sim.fifo::<ChannelMessage>();
        let outbox = sim.fifo::<Packet>();
        let from_scheduler = sim.fifo::<Packet>();
        let my_loc = Location { x: 1, y: 1 };
        let my_pid = 2;
        let oh = Rc::new(OutputHandshake::new(
            my_loc,
            my_pid,
            rcv.clone(),
            outbox.clone(),
            from_scheduler.clone(),
        ));
        sim.add_module(oh);

        let target = gid(2);
        rcv.enq(ChannelMessage::data(
            Data::Tile(Tile::zero()),
            0,
            1,
            0,
            target,
        ));
        rcv.commit();
        sim.run(2);

        assert!(outbox.not_empty(), "request emitted");
        let req = outbox.first();
        assert_eq!(
            req.target,
            Location { x: 0, y: 0 },
            "addressed to the scheduler"
        );
        assert_eq!(req.msg.id, target);
        assert_eq!(
            req.msg.body,
            ChannelMessageBody::Request {
                requester: my_loc,
                requester_pid: my_pid
            },
            "carries this port's own index, not the target's"
        );
        outbox.deq();
        outbox.commit();

        let loc = Location { x: 3, y: 4 };
        from_scheduler.enq(Packet {
            msg: ChannelMessage {
                body: ChannelMessageBody::Response {
                    loc,
                    requester_pid: my_pid,
                },
                id: target,
                thread: 0,
            },
            target: my_loc,
        src: None, });
        from_scheduler.commit();
        sim.run(3);

        assert!(outbox.not_empty(), "data forwarded after resolution");
        let out = outbox.first();
        assert_eq!(
            out.target, loc,
            "tagged with the resolved physical location"
        );
    }

    #[test]
    fn output_caches_resolved_target_across_sends() {
        let mut sim = Simulation::new();
        let rcv = sim.fifo::<ChannelMessage>();
        let outbox = sim.fifo::<Packet>();
        let from_scheduler = sim.fifo::<Packet>();
        let my_loc = Location { x: 0, y: 1 };
        let my_pid = 1;
        let oh = Rc::new(OutputHandshake::new(
            my_loc,
            my_pid,
            rcv.clone(),
            outbox.clone(),
            from_scheduler.clone(),
        ));
        sim.add_module(oh);

        let target = gid(5);
        let loc = Location { x: 2, y: 2 };
        rcv.enq(ChannelMessage::data(
            Data::Tile(Tile::zero()),
            0,
            0,
            0,
            target,
        ));
        rcv.commit();
        sim.run(2);
        outbox.deq();
        outbox.commit();
        from_scheduler.enq(Packet {
            msg: ChannelMessage {
                body: ChannelMessageBody::Response {
                    loc,
                    requester_pid: my_pid,
                },
                id: target,
                thread: 0,
            },
            target: my_loc,
        src: None, });
        from_scheduler.commit();
        sim.run(2);
        outbox.deq();
        outbox.commit();

        // Second send to the same target should skip straight to forwarding —
        // no second Request shows up.
        rcv.enq(ChannelMessage::data(
            Data::Tile(Tile::zero()),
            1,
            1,
            0,
            target,
        ));
        rcv.commit();
        sim.run(2);
        assert!(outbox.not_empty());
        let out = outbox.first();
        assert_eq!(out.target, loc);
        assert!(
            !matches!(out.msg.body, ChannelMessageBody::Request { .. }),
            "no re-request on a cache hit"
        );
    }

    #[test]
    fn readiness_gated_requests_proactively_then_forwards_to_the_header_location() {
        // The cross-chip ingress forward port: (a) issues a readiness Request
        // proactively from its group's `targets` (before any data), (b) never
        // forwards until that Request's Response returns, and (c) addresses the
        // data with the header-seeded cache Location -- NOT the Response's.
        let mut sim = Simulation::new();
        let rcv = sim.fifo::<ChannelMessage>();
        let outbox = sim.fifo::<Packet>();
        let from_scheduler = sim.fifo::<Packet>();
        let my_loc = Location { x: 7, y: 3 };
        let corner = Location { x: 6, y: 6 };
        let target = gid(0);
        let cache: Rc<RefCell<HashMap<GlobalPortID, Location>>> =
            Rc::new(RefCell::new(HashMap::new()));
        let mut tgt_arr = [None; NUM_PORTS];
        tgt_arr[0] = Some(target);
        let targets = Rc::new(RefCell::new(tgt_arr));
        let oh = Rc::new(OutputHandshake::readiness_gated(
            my_loc,
            corner,
            0,
            rcv.clone(),
            outbox.clone(),
            from_scheduler.clone(),
            cache.clone(),
            targets.clone(),
        ));
        sim.add_module(oh);

        // (a) Proactive Request appears with NO data present, addressed to the
        // chip corner, naming the target and carrying this port's own index.
        sim.run(2);
        assert!(
            outbox.not_empty(),
            "readiness Request issued proactively at config time"
        );
        let req = outbox.first();
        assert_eq!(
            req.target, corner,
            "readiness Request addressed to the scheduler corner"
        );
        assert_eq!(req.msg.id, target);
        assert_eq!(
            req.msg.body,
            ChannelMessageBody::Request {
                requester: my_loc,
                requester_pid: 0
            }
        );
        outbox.deq();
        outbox.commit();

        // Data arrives and the header seeds the location, but WITHOUT the
        // readiness Response the port must not forward.
        let header_loc = Location { x: 10, y: 2 };
        cache.borrow_mut().insert(target, header_loc);
        rcv.enq(ChannelMessage::data(
            Data::Tile(Tile::zero()),
            0,
            0,
            0,
            target,
        ));
        rcv.commit();
        sim.run(5);
        assert!(
            !outbox.not_empty(),
            "no forward until the target is confirmed ready"
        );
        assert!(rcv.not_empty(), "data held (peeked), not dropped");

        // (b)+(c) Deliver the readiness Response with a DIFFERENT location; the
        // port forwards, addressing the datum with the header location, proving
        // the Response is a readiness gate only.
        let response_loc = Location { x: 99, y: 99 };
        from_scheduler.enq(Packet {
            msg: ChannelMessage {
                body: ChannelMessageBody::Response {
                    loc: response_loc,
                    requester_pid: 0,
                },
                id: target,
                thread: 0,
            },
            target: my_loc,
        src: None, });
        from_scheduler.commit();
        sim.run(3);
        assert!(
            outbox.not_empty(),
            "forwards once the readiness Response confirms the target"
        );
        let out = outbox.first();
        assert_eq!(
            out.target, header_loc,
            "addressed with the header-seeded location, not the Response's"
        );
        assert!(
            !matches!(out.msg.body, ChannelMessageBody::Request { .. }),
            "the forwarded packet is data, not another Request"
        );
    }

    #[test]
    fn input_answers_only_once_configured_for_the_id() {
        let mut sim = Simulation::new();
        let requests_in = sim.fifo::<Packet>();
        let outbox = sim.fifo::<Packet>();
        let my_loc = Location { x: 5, y: 6 };
        let shared_id: Rc<RefCell<Option<StreamID>>> = Rc::new(RefCell::new(None));
        let ih = Rc::new(InputHandshake::new(
            my_loc,
            0,
            shared_id.clone(),
            requests_in.clone(),
            outbox.clone(),
        ));
        sim.add_module(ih);

        let target = gid(0);
        let requester = Location { x: 7, y: 8 };
        let requester_pid = 3;
        requests_in.enq(Packet {
            msg: ChannelMessage {
                body: ChannelMessageBody::Request {
                    requester,
                    requester_pid,
                },
                id: target,
                thread: 0,
            },
            target: my_loc,
        src: None, });
        requests_in.commit();
        sim.run(3);
        assert!(
            !outbox.not_empty(),
            "not configured for this id yet: request stays parked"
        );

        *shared_id.borrow_mut() = Some(target.sid);
        sim.run(2);
        assert!(outbox.not_empty(), "answers now that the shared id matches");
        let resp = outbox.first();
        assert_eq!(resp.target, requester);
        assert_eq!(
            resp.msg.body,
            ChannelMessageBody::Response {
                loc: my_loc,
                requester_pid
            },
            "requester_pid echoed unchanged so the asker's node can demux to the right port"
        );
        assert_eq!(resp.msg.id, target);
    }
}

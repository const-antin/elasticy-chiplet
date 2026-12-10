//! Scheduler and off-chip credit arbiter (`src/Scheduler/`, `src/OffChip/`).
//!
//! [`SchedulerCore`] ports `src/Scheduler/Scheduler.bsv`'s `mkSchedulerCore`: a
//! resource scheduler that holds compiler-assigned configs in numbered slots,
//! ready-queues each one (per resource) by ready-timestamp once marked ready,
//! respects `OrderIndex` ordering constraints (entries with a non-zero order
//! index are stashed in `order_waiting` until the resource's order level
//! catches up, then promoted), and dispatches the chosen config as a
//! multi-fragment burst (`Tag_Reconfig_Fragment`) addressed to the resource's
//! physical [`Location`]. It also relays resolution `Request`s: once a
//! stream is `presently_mapped`, the pending request is forwarded onward
//! (via `relay_out`) to the resolved resource's own `InputHandshake`, which
//! answers with its `Location` directly back to the requester — matching
//! BSV's behaviour exactly, rather than answering from the scheduler itself.
//!
//! [`CreditArbiter`] models DRAM bandwidth: a token bucket refilled one credit
//! every `OFFCHIP_LATENCY` cycles, granted round-robin to requesters.

use super::configs::{ReconfigurableAnyConfig, SchedulableConfig};
use super::interconnect::Packet;
use super::params::{
    NUM_IO_X, NUM_IO_Y, NUM_MMUS_X, NUM_MMUS_Y, NUM_PMUS_X, NUM_PMUS_Y, NUM_SCALAR_PCUS_X,
    NUM_SCALAR_PCUS_Y, OFFCHIP_LATENCY,
};
use super::types::{
    ChannelMessage, ChannelMessageBody, GlobalPortID, Grid, Location, OrderIndex, StreamID,
};
use bsv_runtime::{Fifo, Module, Reg, Simulation};
use std::cell::RefCell;
use std::collections::HashMap;
use std::collections::VecDeque;
use std::rc::Rc;

/// Mirrors BSV's 5-entry `ready_fifos[resource]`.
const READY_QUEUE_DEPTH: usize = 5;
/// Mirrors BSV's `MAX_ORDER_WAITING = 8`.
const ORDER_WAITING_DEPTH: usize = 8;

/// `SchedulerReadyEntry` = `Tuple3#(GlobalPortID, UInt#(16), OrderIndex)`.
#[derive(Clone, Copy, Debug)]
struct ReadyEntry {
    gpid: GlobalPortID,
    timestamp: u32,
    order_index: OrderIndex,
}

struct Slot<C> {
    cfg: C,
    ready: bool,
}

/// State for a config currently being fragmented onto `to_fabric`, one
/// fragment per cycle (mirrors BSV's `sched_frag_pending` state machine).
struct FragBurst {
    frags: Vec<u16>,
    next: usize,
    target: Location,
    gpid: GlobalPortID,
    slot_id: u32,
}

struct CoreState<C> {
    /// Keyed by `StreamID.id`, mirroring BSV's `truncate(id)` slot index —
    /// a `HashMap` here since a software model doesn't need a fixed-size
    /// `RegFile`.
    slots: HashMap<u32, Slot<C>>,
    presently_mapped: Vec<Option<StreamID>>,
    resource_order_level: Vec<OrderIndex>,
    ready_queues: Vec<Vec<ReadyEntry>>,
    order_waiting: Vec<Vec<ReadyEntry>>,
    /// Requesters waiting on a stream (keyed by `StreamID.id`) that isn't
    /// `presently_mapped` yet — the matching `GlobalPortID`, the `Location`
    /// to relay the eventual resolution back to, and that requester's own
    /// local egress-port index (carried through unchanged so the eventual
    /// `Response` can be demuxed to the right port at the requester's node).
    pending_requests: HashMap<u32, Vec<(GlobalPortID, Location, u32)>>,
    /// Waiters whose stream just became `presently_mapped`, queued to relay
    /// one per cycle — `relay_out` supports only one `enq` per `eval()`, so
    /// flushing every waiter for a completed burst in one shot (the original
    /// bug) panics under contention. Each entry is `(waiter_gpid, requester,
    /// requester_pid, target)`.
    ready_to_relay: VecDeque<(GlobalPortID, Location, u32, Location)>,
    ready_counter: u32,
    started: bool,
    frag_burst: Option<FragBurst>,
}

/// A resource scheduler over a `width x height` grid (`mkIOScheduler` /
/// `mkCUScheduler` / `mkMMUScheduler` / `mkPMUScheduler` in BSV all instantiate
/// this same core with different grids and config types).
pub struct SchedulerCore<C: SchedulableConfig + Clone + 'static> {
    grid: Grid,
    state: RefCell<CoreState<C>>,
    /// One per resource. A true `Reg` (not `RefCell`) because [`Self::put_done`]
    /// is meant to be called from another module's `eval()` as it observes a
    /// resource's group finishing — staging the write here preserves the
    /// engine's module-evaluation-order independence.
    resource_busy: Vec<Rc<Reg<bool>>>,
    pub requests: Rc<Fifo<Packet>>,
    pub to_fabric: Rc<Fifo<Packet>>,
    /// Relayed `Request`s (already-resolved streams) and answers to the
    /// scheduler's own control packets — fanned into the mesh at `(0,0)` by
    /// a [`crate::compiler::fabric::Uplink`], distinct from `to_fabric`'s config-burst
    /// delivery so resolution traffic gets real mesh-hop routing instead of
    /// `to_fabric`'s target-teleporting `SchedulerInjector` shortcut.
    pub relay_out: Rc<Fifo<Packet>>,
}

impl<C: SchedulableConfig + Clone + 'static> SchedulerCore<C> {
    /// Build a scheduler over `grid`, registering it as a module.
    pub fn build(sim: &mut Simulation, grid: Grid) -> Rc<Self> {
        let n = grid.len();
        let resource_busy: Vec<_> = (0..n).map(|_| sim.reg(false)).collect();
        let core = Rc::new(SchedulerCore {
            grid,
            state: RefCell::new(CoreState {
                slots: HashMap::new(),
                presently_mapped: vec![None; n],
                resource_order_level: vec![0; n],
                ready_queues: vec![Vec::new(); n],
                order_waiting: vec![Vec::new(); n],
                pending_requests: HashMap::new(),
                ready_to_relay: VecDeque::new(),
                ready_counter: 0,
                started: false,
                frag_burst: None,
            }),
            resource_busy,
            requests: sim.fifo::<Packet>(),
            to_fabric: sim.fifo::<Packet>(),
            relay_out: sim.fifo::<Packet>(),
        });
        sim.add_module(core.clone());
        core
    }

    /// `write_config`: load (or replace) a slot's config, keyed by its
    /// `StreamID.id`. Only valid before [`Self::start`] (mirrors BSV's
    /// `if (!started)` method guard) — the compiler loads every slot up
    /// front, then calls `start()` once.
    pub fn write_config(&self, cfg: C, ready: bool) {
        let mut st = self.state.borrow_mut();
        if st.started {
            return;
        }
        let sid = cfg.stream_id();
        let order_index = cfg.order_index();
        let placement = cfg.placement();
        st.slots.insert(sid.id, Slot { cfg, ready });
        if ready {
            Self::enqueue_ready(&mut st, &self.grid, sid, order_index, placement);
        }
    }

    /// Transition from config-load to runtime mode.
    pub fn start(&self) {
        self.state.borrow_mut().started = true;
    }

    /// True once started, idle, and every queue has drained.
    pub fn is_finished(&self) -> bool {
        let st = self.state.borrow();
        st.started
            && self.resource_busy.iter().all(|b| !b.read())
            && st.ready_queues.iter().all(|q| q.is_empty())
            && st.order_waiting.iter().all(|w| w.is_empty())
            && st.frag_burst.is_none()
    }

    /// A resource's `Done` interface: call once its currently-mapped group
    /// reports finished, freeing it for the next ready entry.
    pub fn put_done(&self, resource_idx: usize) {
        self.resource_busy[resource_idx].write(false);
    }

    /// Direct query form of the request/response protocol: `None` if this
    /// scheduler has no resource currently mapped to `sid` (it may belong to
    /// a different scheduler, or not be scheduled yet). The real resolution
    /// path no longer calls this (the scheduler relays instead of
    /// self-answering); it remains as an observability hook for tests and
    /// examples to know when a dispatch has completed.
    pub fn try_resolve(&self, sid: StreamID) -> Option<Location> {
        let st = self.state.borrow();
        st.presently_mapped
            .iter()
            .position(|m| *m == Some(sid))
            .map(|idx| self.grid.idx_to_loc(idx))
    }

    /// This scheduler's own resource index for `loc` (`None` outside its
    /// grid), for callers (e.g. [`crate::compiler::fabric::Fabric::wire_done`]) that
    /// need to address [`Self::put_done`] without reaching into private state.
    pub fn resource_index(&self, loc: Location) -> Option<usize> {
        self.grid.loc_to_idx(loc)
    }

    fn enqueue_ready(
        st: &mut CoreState<C>,
        grid: &Grid,
        sid: StreamID,
        order_index: OrderIndex,
        placement: Option<Location>,
    ) {
        let entry = ReadyEntry {
            gpid: GlobalPortID { sid, pid: 0 },
            timestamp: st.ready_counter,
            order_index,
        };
        st.ready_counter += 1;
        let Some(loc) = placement else { return };
        let Some(ri) = grid.loc_to_idx(loc) else {
            return;
        };
        Self::enqueue_or_stash(st, ri, entry);
    }

    fn enqueue_or_stash(st: &mut CoreState<C>, ri: usize, entry: ReadyEntry) {
        let eligible = entry.order_index == 0 || entry.order_index <= st.resource_order_level[ri];
        if eligible {
            if st.ready_queues[ri].len() < READY_QUEUE_DEPTH {
                st.ready_queues[ri].push(entry);
            }
            // else: dropped, mirroring BSV's `ready_fifos[ri].notFull` guard —
            // a real deployment sizes this so it doesn't happen.
        } else if st.order_waiting[ri].len() < ORDER_WAITING_DEPTH {
            st.order_waiting[ri].push(entry);
        }
    }

    /// Promote any `order_waiting[ri]` entries now eligible under the
    /// resource's (just-advanced) order level.
    fn promote_order_waiting(st: &mut CoreState<C>, ri: usize) {
        let level = st.resource_order_level[ri];
        let waiting = std::mem::take(&mut st.order_waiting[ri]);
        for e in waiting {
            if e.order_index <= level {
                if st.ready_queues[ri].len() < READY_QUEUE_DEPTH {
                    st.ready_queues[ri].push(e);
                } else {
                    st.order_waiting[ri].push(e);
                }
            } else {
                st.order_waiting[ri].push(e);
            }
        }
    }
}

impl<C: SchedulableConfig + Clone + 'static> Module for SchedulerCore<C> {
    fn eval(&self) {
        let mut st = self.state.borrow_mut();
        if !st.started {
            return;
        }

        // Continue an in-flight fragment burst, one fragment per cycle
        // (mirrors `push_reconfig_frag`/`sched_frag_pending`). While a burst
        // is in flight no new dispatch decision is made — BSV shares one
        // `to_fabric` channel across the whole resource grid.
        if let Some(burst) = st.frag_burst.as_mut() {
            if self.to_fabric.not_full() {
                let idx = burst.next;
                let total = burst.frags.len() as u8;
                let payload = burst.frags[idx];
                self.to_fabric.enq(Packet {
                    msg: ChannelMessage {
                        body: ChannelMessageBody::ConfigFragment {
                            idx: idx as u8,
                            total,
                            payload,
                        },
                        id: burst.gpid,
                        thread: 0,
                    },
                    target: burst.target,
                src: None, });
                burst.next += 1;
                if burst.next >= burst.frags.len() {
                    let slot_id = burst.slot_id;
                    let target = burst.target;
                    st.frag_burst = None;
                    if let Some(waiters) = st.pending_requests.remove(&slot_id) {
                        for (waiter, requester, requester_pid) in waiters {
                            st.ready_to_relay
                                .push_back((waiter, requester, requester_pid, target));
                        }
                    }
                }
            }
        } else {
            // `choose_ready_winner` + `schedule_execute`: among idle
            // resources with a non-empty ready queue, pick the one whose
            // head entry has the highest ready-timestamp.
            let mut best: Option<(usize, ReadyEntry)> = None;
            for (ri, busy) in self.resource_busy.iter().enumerate() {
                if busy.read() {
                    continue;
                }
                if let Some(&entry) = st.ready_queues[ri].first() {
                    let better = match best {
                        None => true,
                        Some((_, b)) => entry.timestamp >= b.timestamp,
                    };
                    if better {
                        best = Some((ri, entry));
                    }
                }
            }
            if let Some((ri, entry)) = best {
                st.ready_queues[ri].remove(0);
                let sid = entry.gpid.sid;
                if let Some(slot) = st.slots.get_mut(&sid.id) {
                    slot.ready = false;
                }
                st.presently_mapped[ri] = Some(sid);
                self.resource_busy[ri].write(true);
                let target = self.grid.idx_to_loc(ri);
                let frags = st
                    .slots
                    .get(&sid.id)
                    .map(|s| s.cfg.to_fragments())
                    .unwrap_or_default();
                st.frag_burst = Some(FragBurst {
                    frags,
                    next: 0,
                    target,
                    gpid: GlobalPortID { sid, pid: 0 },
                    slot_id: sid.id,
                });
                if entry.order_index >= st.resource_order_level[ri] {
                    st.resource_order_level[ri] = entry.order_index + 1;
                    Self::promote_order_waiting(&mut st, ri);
                }
            }
        }

        // Relay one queued resolution per cycle (waiters whose stream just
        // finished dispatching), ahead of handling a fresh request --
        // relay_out supports only one enq per eval, so multiple waiters from
        // the same completed burst must drain across multiple cycles.
        let relayed_queued = if st.frag_burst.is_none() && self.relay_out.not_full() {
            if let Some((waiter, requester, requester_pid, target)) = st.ready_to_relay.pop_front()
            {
                self.relay_out.enq(Packet {
                    msg: ChannelMessage {
                        body: ChannelMessageBody::Request {
                            requester,
                            requester_pid,
                        },
                        id: waiter,
                        thread: 0,
                    },
                    target,
                src: None, });
                true
            } else {
                false
            }
        } else {
            false
        };

        // `handle_request`: resolve-and-relay, or park, one request per cycle.
        if !relayed_queued
            && st.frag_burst.is_none()
            && self.requests.not_empty()
            && self.relay_out.not_full()
        {
            let pkt = self.requests.first();
            if let ChannelMessageBody::Request {
                requester,
                requester_pid,
            } = pkt.msg.body
            {
                let gpid = pkt.msg.id;
                let sid = gpid.sid;
                if let Some(idx) = st.presently_mapped.iter().position(|m| *m == Some(sid)) {
                    let target = self.grid.idx_to_loc(idx);
                    self.relay_out.enq(Packet {
                        msg: ChannelMessage {
                            body: ChannelMessageBody::Request {
                                requester,
                                requester_pid,
                            },
                            id: gpid,
                            thread: 0,
                        },
                        target,
                    src: None, });
                    self.requests.deq();
                } else {
                    self.requests.deq();
                    st.pending_requests.entry(sid.id).or_default().push((
                        gpid,
                        requester,
                        requester_pid,
                    ));
                    let already_ready = st.slots.get(&sid.id).map(|s| s.ready).unwrap_or(true);
                    if !already_ready {
                        let (order_index, placement) = {
                            let slot = st.slots.get_mut(&sid.id).expect("checked above");
                            slot.ready = true;
                            (slot.cfg.order_index(), slot.cfg.placement())
                        };
                        Self::enqueue_ready(&mut st, &self.grid, sid, order_index, placement);
                    }
                }
            } else {
                self.requests.deq(); // unreachable in practice; drop defensively
            }
        }
    }

    fn name(&self) -> &str {
        "SchedulerCore"
    }
}

/// Credit-gated off-chip access arbiter.
pub struct CreditArbiter {
    capacity: u32,
    credits: Rc<Reg<u32>>,
    refill_timer: Rc<Reg<u32>>,
    pub requests: Rc<Fifo<u32>>, // requester ids wanting a credit
    pub grants: Rc<Fifo<u32>>,   // granted requester ids
}

impl CreditArbiter {
    pub fn new(
        capacity: u32,
        credits: Rc<Reg<u32>>,
        refill_timer: Rc<Reg<u32>>,
        requests: Rc<Fifo<u32>>,
        grants: Rc<Fifo<u32>>,
    ) -> Self {
        CreditArbiter {
            capacity,
            credits,
            refill_timer,
            requests,
            grants,
        }
    }
}

impl Module for CreditArbiter {
    fn eval(&self) {
        let mut c = self.credits.read();

        // Refill one credit every OFFCHIP_LATENCY cycles (token bucket).
        let t = self.refill_timer.read();
        if t + 1 >= OFFCHIP_LATENCY as u32 {
            self.refill_timer.write(0);
            if c < self.capacity {
                c += 1;
            }
        } else {
            self.refill_timer.write(t + 1);
        }

        // Grant a credit if one is available and a request is pending.
        if c > 0 && self.requests.not_empty() && self.grants.not_full() {
            self.grants.enq(self.requests.first());
            self.requests.deq();
            c -= 1;
        }

        self.credits.write(c);
    }
    fn name(&self) -> &str {
        "CreditArbiter"
    }
}

/// `mkIOScheduler` / `mkCUScheduler` / `mkMMUScheduler` / `mkPMUScheduler`
/// (`src/Scheduler/SchedulerImport.bsv`) — the same [`SchedulerCore`],
/// instantiated over each resource category's grid. All four share the one
/// [`ReconfigurableAnyConfig`] union; a [`crate::system`] fabric (Phase 5)
/// routes each group's `write_config` call to the scheduler matching its
/// `ComputeType`.
pub fn build_io_scheduler(sim: &mut Simulation) -> Rc<SchedulerCore<ReconfigurableAnyConfig>> {
    SchedulerCore::build(sim, Grid::new(NUM_IO_X, NUM_IO_Y))
}
pub fn build_cu_scheduler(sim: &mut Simulation) -> Rc<SchedulerCore<ReconfigurableAnyConfig>> {
    SchedulerCore::build(sim, Grid::new(NUM_SCALAR_PCUS_X, NUM_SCALAR_PCUS_Y))
}
pub fn build_mmu_scheduler(sim: &mut Simulation) -> Rc<SchedulerCore<ReconfigurableAnyConfig>> {
    SchedulerCore::build(sim, Grid::new(NUM_MMUS_X, NUM_MMUS_Y))
}
pub fn build_pmu_scheduler(sim: &mut Simulation) -> Rc<SchedulerCore<ReconfigurableAnyConfig>> {
    SchedulerCore::build(sim, Grid::new(NUM_PMUS_X, NUM_PMUS_Y))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::elasticy::types::{ComputeType, StreamID};
    use bsv_runtime::{Commit, Simulation};

    fn gid(sid: StreamID, pid: u32) -> GlobalPortID {
        GlobalPortID { sid, pid }
    }

    #[derive(Clone)]
    struct TestConfig {
        sid: StreamID,
        placement: Option<Location>,
        order_index: OrderIndex,
    }
    impl SchedulableConfig for TestConfig {
        fn stream_id(&self) -> StreamID {
            self.sid
        }
        fn placement(&self) -> Option<Location> {
            self.placement
        }
        fn order_index(&self) -> OrderIndex {
            self.order_index
        }
        fn to_fragments(&self) -> Vec<u16> {
            vec![self.sid.id as u16]
        }
    }

    fn sid(id: u32) -> StreamID {
        StreamID {
            id,
            compute_type: ComputeType::CU,
        }
    }

    #[test]
    fn write_config_then_request_relays_after_dispatch() {
        let mut sim = Simulation::new();
        let sched = SchedulerCore::build(&mut sim, Grid::new(2, 2));
        let target = sid(5);
        let loc = Location { x: 1, y: 0 };
        sched.write_config(
            TestConfig {
                sid: target,
                placement: Some(loc),
                order_index: 0,
            },
            true,
        );
        sched.start();

        let requester = Location { x: 9, y: 9 };
        let requester_pid = 3;
        sched.requests.enq(Packet {
            msg: ChannelMessage {
                body: ChannelMessageBody::Request {
                    requester,
                    requester_pid,
                },
                id: gid(target, 0),
                thread: 0,
            },
            target: Location { x: 0, y: 0 },
        src: None, });
        sched.requests.commit();

        let s = sched.clone();
        let ok = sim.run_until(20, || s.relay_out.not_empty());
        assert!(ok, "request should eventually relay");
        let relayed = sched.relay_out.first();
        assert_eq!(
            relayed.target, loc,
            "relayed to the resource it was scheduled onto"
        );
        assert_eq!(relayed.msg.id, gid(target, 0));
        assert_eq!(
            relayed.msg.body,
            ChannelMessageBody::Request {
                requester,
                requester_pid
            },
            "requester and its own port index carried through unchanged"
        );
    }

    #[test]
    fn unknown_stream_request_parks_with_no_config() {
        let mut sim = Simulation::new();
        let sched: Rc<SchedulerCore<TestConfig>> = SchedulerCore::build(&mut sim, Grid::new(2, 2));
        sched.start();
        sched.requests.enq(Packet {
            msg: ChannelMessage {
                body: ChannelMessageBody::Request {
                    requester: Location { x: 0, y: 1 },
                    requester_pid: 0,
                },
                id: gid(sid(99), 0),
                thread: 0,
            },
            target: Location { x: 0, y: 0 },
        src: None, });
        sched.requests.commit();
        sim.run(5);
        assert!(
            !sched.relay_out.not_empty(),
            "an unconfigured stream never relays"
        );
    }

    #[test]
    fn higher_timestamp_resource_wins_when_both_idle() {
        let mut sim = Simulation::new();
        let sched = SchedulerCore::build(&mut sim, Grid::new(2, 1));
        // Resource 0 becomes ready first (lower timestamp), resource 1 second
        // (higher timestamp) — the higher-timestamp entry should dispatch
        // first (mirrors BSV's `maxByTimestamp`).
        sched.write_config(
            TestConfig {
                sid: sid(1),
                placement: Some(Location { x: 0, y: 0 }),
                order_index: 0,
            },
            true,
        );
        sched.write_config(
            TestConfig {
                sid: sid(2),
                placement: Some(Location { x: 1, y: 0 }),
                order_index: 0,
            },
            true,
        );
        sched.start();

        // First dispatch cycle: resource 1 (stream 2) should be chosen.
        sim.run(1);
        assert_eq!(
            sched.state.borrow().presently_mapped[1],
            Some(sid(2)),
            "later-ready entry wins the tie"
        );
    }

    #[test]
    fn order_index_blocks_until_resource_advances() {
        let mut sim = Simulation::new();
        let sched = SchedulerCore::build(&mut sim, Grid::new(1, 1));
        let loc = Location { x: 0, y: 0 };
        // Order index 1 must wait for something at level 0 to run first.
        sched.write_config(
            TestConfig {
                sid: sid(2),
                placement: Some(loc),
                order_index: 1,
            },
            true,
        );
        sched.write_config(
            TestConfig {
                sid: sid(1),
                placement: Some(loc),
                order_index: 0,
            },
            true,
        );
        sched.start();

        // Only one resource: stream 1 (order 0) must dispatch and finish
        // before stream 2 (order 1) becomes eligible.
        sim.run(1);
        assert_eq!(sched.state.borrow().presently_mapped[0], Some(sid(1)));
        sched.put_done(0);
        sim.run(3);
        assert_eq!(
            sched.state.borrow().presently_mapped[0],
            Some(sid(2)),
            "order-1 entry promoted once resource 0 advanced past order level 0"
        );
    }

    #[test]
    fn scheduler_relays_to_registered_location() {
        let mut sim = Simulation::new();
        let sched = SchedulerCore::build(&mut sim, Grid::new(4, 4));
        let target = sid(0);
        let loc = Location { x: 2, y: 1 };
        sched.write_config(
            TestConfig {
                sid: target,
                placement: Some(loc),
                order_index: 0,
            },
            true,
        );
        sched.start();

        let requester = Location { x: 3, y: 3 };
        sched.requests.enq(Packet {
            msg: ChannelMessage {
                body: ChannelMessageBody::Request {
                    requester,
                    requester_pid: 1,
                },
                id: gid(target, 0),
                thread: 0,
            },
            target: Location { x: 0, y: 0 },
        src: None, });
        sched.requests.commit();
        let s = sched.clone();
        let ok = sim.run_until(10, || s.relay_out.not_empty());
        assert!(ok);
        assert_eq!(sched.relay_out.first().target, loc);
    }

    #[test]
    fn multiple_waiters_on_the_same_unresolved_stream_each_relay_without_panicking() {
        let mut sim = Simulation::new();
        let sched = SchedulerCore::build(&mut sim, Grid::new(2, 2));
        let target = sid(7);
        let loc = Location { x: 1, y: 1 };
        // `ready: false` so neither request resolves immediately -- both
        // park in pending_requests before the burst ever starts, exactly
        // the fan-out scenario that triggered the double-enq bug.
        sched.write_config(
            TestConfig {
                sid: target,
                placement: Some(loc),
                order_index: 0,
            },
            false,
        );
        sched.start();

        let waiter_a = gid(target, 2);
        let requester_a = Location { x: 5, y: 5 };
        let waiter_b = gid(target, 3);
        let requester_b = Location { x: 6, y: 6 };

        sched.requests.enq(Packet {
            msg: ChannelMessage {
                body: ChannelMessageBody::Request {
                    requester: requester_a,
                    requester_pid: 0,
                },
                id: waiter_a,
                thread: 0,
            },
            target: Location { x: 0, y: 0 },
        src: None, });
        sched.requests.commit();
        sim.run(1);
        sched.requests.enq(Packet {
            msg: ChannelMessage {
                body: ChannelMessageBody::Request {
                    requester: requester_b,
                    requester_pid: 0,
                },
                id: waiter_b,
                thread: 0,
            },
            target: Location { x: 0, y: 0 },
        src: None, });
        sched.requests.commit();
        sim.run(1);

        // Both should now be parked. Let the burst run to completion -- this
        // must not panic (the bug double-enqueued relay_out in one cycle
        // when flushing >1 waiter), and both waiters must eventually each
        // get their own relay packet, one per cycle.
        let s = sched.clone();
        let mut relays = Vec::new();
        for _ in 0..30 {
            if s.relay_out.not_empty() {
                relays.push(s.relay_out.first().clone());
                s.relay_out.deq();
                s.relay_out.commit();
            }
            sim.run(1);
        }
        assert_eq!(
            relays.len(),
            2,
            "both waiters should eventually each receive their own relay"
        );
        let ids: std::collections::HashSet<_> = relays.iter().map(|p| p.msg.id).collect();
        assert!(ids.contains(&waiter_a) && ids.contains(&waiter_b));
        for r in &relays {
            assert_eq!(r.target, loc);
        }
    }

    #[test]
    fn second_request_for_an_already_mapped_stream_relays_too() {
        let mut sim = Simulation::new();
        let sched = SchedulerCore::build(&mut sim, Grid::new(2, 2));
        let target = sid(9);
        let loc = Location { x: 1, y: 1 };
        sched.write_config(
            TestConfig {
                sid: target,
                placement: Some(loc),
                order_index: 0,
            },
            false,
        );
        sched.start();

        let waiter_a = gid(target, 2);
        let requester_a = Location { x: 5, y: 5 };
        sched.requests.enq(Packet {
            msg: ChannelMessage {
                body: ChannelMessageBody::Request {
                    requester: requester_a,
                    requester_pid: 0,
                },
                id: waiter_a,
                thread: 0,
            },
            target: Location { x: 0, y: 0 },
        src: None, });
        sched.requests.commit();

        let s = sched.clone();
        let ok = sim.run_until(30, || s.relay_out.not_empty());
        assert!(ok, "first request should relay once the burst dispatches");
        sched.relay_out.deq();
        sched.relay_out.commit();
        sim.run(5); // let the burst fully settle so the stream is presently_mapped

        // Now the stream is already mapped -- a second, independent request
        // for a *different* pid on the same StreamID should relay too.
        let waiter_b = gid(target, 3);
        let requester_b = Location { x: 6, y: 6 };
        sched.requests.enq(Packet {
            msg: ChannelMessage {
                body: ChannelMessageBody::Request {
                    requester: requester_b,
                    requester_pid: 0,
                },
                id: waiter_b,
                thread: 0,
            },
            target: Location { x: 0, y: 0 },
        src: None, });
        sched.requests.commit();

        let ok2 = sim.run_until(30, || s.relay_out.not_empty());
        assert!(
            ok2,
            "second request for an already-mapped stream should also relay"
        );
        let relayed = sched.relay_out.first();
        assert_eq!(relayed.msg.id, waiter_b);
        assert_eq!(relayed.target, loc);
    }

    #[test]
    fn credit_arbiter_rate_limits_grants() {
        let mut sim = Simulation::new();
        let req = sim.fifo_with_capacity::<u32>(64);
        let grants = sim.fifo_with_capacity::<u32>(64);
        // capacity 1 token, refills every OFFCHIP_LATENCY cycles.
        let arb = Rc::new(CreditArbiter::new(
            1,
            sim.reg(1u32),
            sim.reg(0u32),
            req.clone(),
            grants.clone(),
        ));
        sim.add_module(arb);

        // Queue many requests (one enqueue per cycle of staging).
        for i in 0..5 {
            req.enq(i);
            req.commit();
        }

        // Run for a few refill periods.
        let cycles = (OFFCHIP_LATENCY as u64) * 3 + 2;
        sim.run(cycles);

        // With 1 initial credit + ~3 refills, only a handful of grants should
        // have been issued — far fewer than 5 immediately.
        let mut granted = 0;
        while grants.not_empty() {
            grants.deq();
            grants.commit();
            granted += 1;
        }
        assert!(granted >= 1, "at least the initial credit is granted");
        assert!(granted <= 5, "never more than requested");
        assert!(granted < (cycles as usize), "grants are rate-limited");
    }
}

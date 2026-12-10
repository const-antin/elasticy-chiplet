//! Top-level fabric: wires the credit-based [`super::interconnect::Mesh`],
//! the [`super::scheduler::SchedulerCore`] instances, and any number of
//! placed groups into one runnable system.
//!
//! Mesh node `(0,0)` is reserved for the four schedulers ([`Fabric::place`]
//! rejects it). [`Fabric::place`] wires a group's ports:
//! - **Egress**: each port gets its own [`super::handshake::OutputHandshake`],
//!   resolving its (already `Egress`-tagged) target through the mesh.
//! - **Ingress**: each port gets its own [`super::handshake::InputHandshake`],
//!   answering relayed resolution requests; a [`Demux`] still routes ordinary
//!   data straight to the group's `recvs[pid]` as before.
//! - **`Uplink`**: a small per-node crossbar that sorts every port's ready
//!   outgoing `Packet` (both handshake kinds) into the matching one of the
//!   node's [`super::interconnect::Mesh`] injection lanes
//!   ([`Mesh::out_lane_index`]) -- up to one admission per distinct out-port
//!   per cycle, not one admission total, so a self-loop token and a data
//!   packet bound elsewhere can both leave in the same cycle instead of
//!   queueing behind each other purely because they share a node. Plays the
//!   same role for [`SchedulerIngress`]'s sibling `Uplink` at node `(0,0)`
//!   for the four schedulers' `relay_out`.
//!
//! [`place_group`] is the chip-corner-parameterized core of [`Fabric::place`]:
//! [`super::multichip::MultiChipSystem`] calls it directly with each chip's
//! own scheduler corner (instead of always `(0,0)`) to place a group there,
//! and reuses [`SchedulerInjector`]/[`SchedulerIngress`]/[`Uplink`]/
//! [`DoneRelay`] (all `pub(crate)` with their own constructors for exactly
//! this reason) to build its own per-chip scheduler wiring.

use super::configs::{ReconfigurableAnyConfig, SchedulableConfig};
use super::groups::adapters::Layer;
use super::handshake::{InputHandshake, OutputHandshake};
use super::interconnect::{Mesh, Packet, NUM_OUT_PORTS};
use super::params::NUM_PORTS;
use super::scheduler::SchedulerCore;
use super::trace::Tracer;
use super::types::{ChannelMessageBody, ComputeType, GlobalPortID, Grid, Location, StreamID};
use bsv_runtime::{Fifo, Module, Simulation};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::rc::Rc;

/// A shared, per-node handshake-resolution cache: `GlobalPortID -> Location`.
/// A cross-chip ingress node's [`Demux`] seeds this from [`ChannelMessageBody::
/// StreamTarget`] headers, and the node's forward-port `OutputHandshake`s read
/// their target *location* from it instead of round-tripping the scheduler for
/// it (they still handshake for readiness — see
/// [`super::handshake::OutputHandshake::readiness_gated`] and
/// [`super::multichip::MultiChipSystem::place_ingress`]).
pub(crate) type TargetCache = Rc<RefCell<HashMap<GlobalPortID, Location>>>;

/// Drains a scheduler's fragment-dispatch output into the mesh at the
/// fragment's own (resource-resolved) target.
pub(crate) struct SchedulerInjector {
    pub(crate) mesh: Rc<Mesh>,
    pub(crate) to_fabric: Rc<Fifo<Packet>>,
}
impl SchedulerInjector {
    pub(crate) fn new(mesh: Rc<Mesh>, to_fabric: Rc<Fifo<Packet>>) -> Self {
        SchedulerInjector { mesh, to_fabric }
    }
}
impl Module for SchedulerInjector {
    fn eval(&self) {
        if !self.to_fabric.not_empty() {
            return;
        }
        let pkt = self.to_fabric.first();
        let node = self
            .mesh
            .node_index(pkt.target.x as usize, pkt.target.y as usize);
        let lane = self.mesh.inject_toward(node, pkt.target);
        if lane.not_full() {
            // Note: We do not record inject events for scheduler fragments since
            // the scheduler is infrastructure, not a placed group. Only group injections
            // are recorded (via Uplink at placed group nodes).
            lane.enq(pkt);
            self.to_fabric.deq();
        }
    }
    fn name(&self) -> &str {
        "SchedulerInjector"
    }
}

pub(crate) type AnyScheduler = SchedulerCore<ReconfigurableAnyConfig>;

/// See [`Fabric::wire_done`].
pub(crate) struct DoneRelay {
    pub(crate) scheduler: Rc<AnyScheduler>,
    pub(crate) resource_idx: usize,
    pub(crate) is_done: Box<dyn Fn() -> bool>,
    pub(crate) seen_false: Cell<bool>,
}
impl DoneRelay {
    pub(crate) fn new(
        scheduler: Rc<AnyScheduler>,
        resource_idx: usize,
        is_done: Box<dyn Fn() -> bool>,
    ) -> Self {
        DoneRelay {
            scheduler,
            resource_idx,
            is_done,
            seen_false: Cell::new(false),
        }
    }
}
impl Module for DoneRelay {
    fn eval(&self) {
        if (self.is_done)() {
            if self.seen_false.get() {
                self.scheduler.put_done(self.resource_idx);
                self.seen_false.set(false);
            }
        } else {
            self.seen_false.set(true);
        }
    }
    fn name(&self) -> &str {
        "DoneRelay"
    }
}

/// A per-node crossbar: sorts every ready outbox's packet into the mesh
/// injection lane matching its own target ([`Mesh::out_lane_index`]), one
/// admission per distinct out-port per cycle (not one admission total) --
/// so packets bound for different out-ports (e.g. a self-loop token
/// targeting this same node's `Deliver`, and a data packet targeting a
/// neighbor's `Dir`) can both leave in the same cycle instead of queueing
/// behind each other purely because they share a node. Used both per
/// placed-group node (fanning in every port's `OutputHandshake`/
/// `InputHandshake` outbox) and at node `(0,0)` (fanning in the four
/// schedulers' `relay_out`) -- and at each chip's own corner in a multi-chip
/// mesh ([`super::multichip::MultiChipSystem`]).
pub(crate) struct Uplink {
    pub(crate) outboxes: Vec<Rc<Fifo<Packet>>>,
    pub(crate) outbox_ports: Vec<u32>,  // Port index for each outbox (for tracing)
    pub(crate) mesh: Rc<Mesh>,
    pub(crate) node: usize,
    pub(crate) tracer: Option<Rc<Tracer>>,
}
impl Uplink {
    pub(crate) fn new(outboxes: Vec<Rc<Fifo<Packet>>>, mesh: Rc<Mesh>, node: usize) -> Self {
        let outbox_ports = vec![0u32; outboxes.len()];
        Uplink {
            outboxes,
            outbox_ports,
            mesh,
            node,
            tracer: None,
        }
    }

    pub(crate) fn with_tracer(
        outboxes: Vec<Rc<Fifo<Packet>>>,
        mesh: Rc<Mesh>,
        node: usize,
        tracer: Rc<Tracer>,
    ) -> Self {
        let outbox_ports = vec![0u32; outboxes.len()];
        Uplink {
            outboxes,
            outbox_ports,
            mesh,
            node,
            tracer: Some(tracer),
        }
    }

    pub(crate) fn with_ports(
        outboxes: Vec<Rc<Fifo<Packet>>>,
        mesh: Rc<Mesh>,
        node: usize,
        outbox_ports: Vec<u32>,
    ) -> Self {
        Uplink {
            outboxes,
            outbox_ports,
            mesh,
            node,
            tracer: None,
        }
    }

    pub(crate) fn with_ports_and_tracer(
        outboxes: Vec<Rc<Fifo<Packet>>>,
        mesh: Rc<Mesh>,
        node: usize,
        outbox_ports: Vec<u32>,
        tracer: Rc<Tracer>,
    ) -> Self {
        Uplink {
            outboxes,
            outbox_ports,
            mesh,
            node,
            tracer: Some(tracer),
        }
    }
}
impl Module for Uplink {
    fn eval(&self) {
        let mut claimed = [false; NUM_OUT_PORTS];
        for (idx, src) in self.outboxes.iter().enumerate() {
            if !src.not_empty() {
                continue;
            }
            let pkt = src.first();
            let out_idx = self.mesh.out_lane_index(self.node, pkt.target);
            if claimed[out_idx] {
                continue; // this out-port's lane already admitted a packet this cycle
            }
            let lane = self.mesh.inject_lane(self.node, out_idx);
            if lane.not_full() {
                // Record inject event if tracer exists
                if let Some(ref tracer) = self.tracer {
                    // Look up which group is at this node to record as the source
                    let node_loc = self.mesh.grid().idx_to_loc(self.node);
                    if let Some(src_group) = self.mesh.location_to_group(node_loc) {
                        let src_port = self.outbox_ports.get(idx).copied().unwrap_or(pkt.msg.id.pid);
                        tracer.record_inject(src_group, src_port, &pkt.msg);
                    }
                }
                lane.enq(pkt);
                src.deq();
                claimed[out_idx] = true;
            }
        }
    }
    fn name(&self) -> &str {
        "Uplink"
    }
}

/// Per-group ingress demux: ordinary data goes to `recvs[pid]` as before.
/// Relayed `Request`s are routed by `id.pid` (the *target* port being
/// resolved, i.e. this node's own ingress port) to the matching
/// `InputHandshake`. `Response`s are routed by `requester_pid` (the *asking*
/// `OutputHandshake`'s own local egress index, echoed back unchanged from
/// the original `Request`) instead — `id.pid` on a `Response` names the
/// resolved target, not the asker, so using it here would misdeliver
/// whenever a requester's egress-port index differs from the target's port.
pub(crate) struct Demux {
    /// One delivery buffer per VC ([`Mesh::deliver_vcs`]) plus the reserved
    /// control lane ([`Mesh::deliver_ctrl`]), not one shared per-node buffer:
    /// `Request`/`Response` control traffic must never be head-of-line
    /// blocked behind a data packet whose destination port happens to be
    /// backpressured -- that couples "can't route to a resource" with "that
    /// resource is momentarily full", exactly the kind of spurious deadlock a
    /// control-plane message must never suffer. Since `vc_of` keys ordinary
    /// data on the target's `pid` and `NUM_VC == NUM_PORTS`, each data VC is
    /// effectively its own port's queue; `Request`/`Response` always land on
    /// the extra control lane instead of a data pid's lane, since a
    /// `Response`'s `id.pid`/`requester_pid` name a port on some *other*
    /// node, not a real queue here, and could otherwise alias this node's
    /// own same-numbered data port (see [`super::interconnect::VC_SLOTS`]).
    pub(crate) deliver: Vec<Rc<Fifo<Packet>>>,
    pub(crate) recvs: Layer,
    pub(crate) input_requests: Vec<Rc<Fifo<Packet>>>,
    pub(crate) output_responses: Vec<Rc<Fifo<Packet>>>,
    /// Present only on a cross-chip **ingress** node: a [`ChannelMessageBody::
    /// StreamTarget`] header lands here (routed on the control lane) and its
    /// `gpid -> loc` is inserted, seeding the node's forward-port
    /// `OutputHandshake`s with their onward *location* so they need no
    /// scheduler `Request` to resolve it (they still `Request` for readiness).
    /// `None` everywhere else (ordinary nodes never receive `StreamTarget`s).
    pub(crate) target_cache: Option<TargetCache>,
}
impl Demux {
    pub(crate) fn new(
        deliver: Vec<Rc<Fifo<Packet>>>,
        recvs: Layer,
        input_requests: Vec<Rc<Fifo<Packet>>>,
        output_responses: Vec<Rc<Fifo<Packet>>>,
    ) -> Self {
        Demux {
            deliver,
            recvs,
            input_requests,
            output_responses,
            target_cache: None,
        }
    }

    /// A `Demux` that also seeds `target_cache` from `StreamTarget` headers
    /// (a cross-chip ingress node).
    pub(crate) fn with_target_cache(
        deliver: Vec<Rc<Fifo<Packet>>>,
        recvs: Layer,
        input_requests: Vec<Rc<Fifo<Packet>>>,
        output_responses: Vec<Rc<Fifo<Packet>>>,
        target_cache: TargetCache,
    ) -> Self {
        Demux {
            deliver,
            recvs,
            input_requests,
            output_responses,
            target_cache: Some(target_cache),
        }
    }
}
impl Module for Demux {
    fn eval(&self) {
        for buf in &self.deliver {
            if !buf.not_empty() {
                continue;
            }
            let pkt = buf.first();
            let delivered = match &pkt.msg.body {
                ChannelMessageBody::Request { .. } => {
                    let pid = pkt.msg.id.pid as usize;
                    if pid < self.input_requests.len() && self.input_requests[pid].not_full() {
                        self.input_requests[pid].enq(pkt);
                        true
                    } else {
                        false
                    }
                }
                ChannelMessageBody::Response { requester_pid, .. } => {
                    let pid = *requester_pid as usize;
                    if pid < self.output_responses.len() && self.output_responses[pid].not_full() {
                        self.output_responses[pid].enq(pkt);
                        true
                    } else {
                        false
                    }
                }
                ChannelMessageBody::StreamTarget { gpid, loc } => {
                    // Cross-chip stream header: pre-seed the node's forward
                    // OutputHandshake cache with the resolved onward target
                    // and consume it (never forwarded downstream). Seeding is
                    // idempotent and stale entries are harmless (matching the
                    // OutputHandshake cache's own never-evict policy), so this
                    // needs no per-port routing — any forward port targeting
                    // `gpid` will find the answer here.
                    if let Some(cache) = &self.target_cache {
                        cache.borrow_mut().insert(*gpid, *loc);
                    }
                    true
                }
                _ => {
                    let pid = pkt.msg.id.pid as usize;
                    if pid < self.recvs.len() && self.recvs[pid].not_full() {
                        self.recvs[pid].enq(pkt.msg);
                        true
                    } else {
                        false
                    }
                }
            };
            if delivered {
                buf.deq();
            }
        }
    }
    fn name(&self) -> &str {
        "Demux"
    }
}

/// Drains node `(0,0)`'s deliveries, demuxing by `compute_type` onto the
/// matching scheduler's `requests`.
pub(crate) struct SchedulerIngress {
    /// One delivery buffer per VC ([`Mesh::deliver_vcs`]) plus the reserved
    /// control lane ([`Mesh::deliver_ctrl`]) -- see [`Demux`]'s doc for why a
    /// single shared per-node buffer would let one scheduler's full
    /// `requests` queue head-of-line block every other compute type's
    /// control traffic arriving at this node too. In practice every
    /// deliverable here is a `Request` (see `eval`'s `_ =>` arm), so they all
    /// land on the control lane -- the per-port lanes are included only for
    /// uniformity with [`Demux`].
    pub(crate) deliver: Vec<Rc<Fifo<Packet>>>,
    pub(crate) io: Rc<AnyScheduler>,
    pub(crate) cu: Rc<AnyScheduler>,
    pub(crate) mmu: Rc<AnyScheduler>,
    pub(crate) pmu: Rc<AnyScheduler>,
}
impl SchedulerIngress {
    pub(crate) fn new(
        deliver: Vec<Rc<Fifo<Packet>>>,
        io: Rc<AnyScheduler>,
        cu: Rc<AnyScheduler>,
        mmu: Rc<AnyScheduler>,
        pmu: Rc<AnyScheduler>,
    ) -> Self {
        SchedulerIngress {
            deliver,
            io,
            cu,
            mmu,
            pmu,
        }
    }
}
impl Module for SchedulerIngress {
    fn eval(&self) {
        for buf in &self.deliver {
            if !buf.not_empty() {
                continue;
            }
            let pkt = buf.first();
            let target = match &pkt.msg.body {
                ChannelMessageBody::Request { .. } => match pkt.msg.id.sid.compute_type {
                    ComputeType::IO | ComputeType::Stats => &self.io,
                    ComputeType::CU | ComputeType::MU => &self.cu,
                    ComputeType::MMU => &self.mmu,
                    ComputeType::PMU => &self.pmu,
                },
                _ => {
                    buf.deq(); // not control traffic; nothing else should ever arrive at (0,0)
                    continue;
                }
            };
            if target.requests.not_full() {
                target.requests.enq(pkt);
                buf.deq();
            }
        }
    }
    fn name(&self) -> &str {
        "SchedulerIngress"
    }
}

/// Wire a group's `recvs`/`sends` into `mesh` at `loc`, with each egress
/// port's `OutputHandshake` addressing resolution `Request`s to `sched_corner`
/// (the owning scheduler corner). Shared by the single-chip [`Fabric::place`]
/// (corner `(0,0)`) and the multi-chip [`super::multichip::MultiChipSystem`]
/// (each chip's own corner).
#[allow(clippy::too_many_arguments)]
pub(crate) fn place_group(
    sim: &mut Simulation,
    mesh: &Rc<Mesh>,
    sched_corner: Location,
    loc: Location,
    recvs: Layer,
    sends: Layer,
    id: Rc<RefCell<Option<StreamID>>>,
    tracer: Option<Rc<Tracer>>,
) {
    assert_ne!(
        loc, sched_corner,
        "a chip corner is reserved for scheduler control traffic"
    );
    let node = mesh.node_index(loc.x as usize, loc.y as usize);
    let n = recvs.len();

    let input_requests: Vec<Rc<Fifo<Packet>>> = (0..n).map(|_| sim.fifo::<Packet>()).collect();
    let output_responses: Vec<Rc<Fifo<Packet>>> = (0..n).map(|_| sim.fifo::<Packet>()).collect();
    let mut node_deliver = mesh.deliver_vcs(node);
    node_deliver.push(mesh.deliver_ctrl(node));
    sim.add_module(Rc::new(Demux::new(
        node_deliver,
        recvs,
        input_requests.clone(),
        output_responses.clone(),
    )));

    let mut outboxes: Vec<Rc<Fifo<Packet>>> = Vec::new();
    let mut outbox_ports: Vec<u32> = Vec::new();
    for (pid, requests_in) in input_requests.into_iter().enumerate() {
        let outbox = sim.fifo::<Packet>();
        sim.add_module(Rc::new(InputHandshake::new(
            loc,
            pid as u32,
            id.clone(),
            requests_in,
            outbox.clone(),
        )));
        outboxes.push(outbox);
        outbox_ports.push(pid as u32);
    }
    for (pid, (rcv, from_scheduler)) in sends
        .into_iter()
        .zip(output_responses.into_iter())
        .enumerate()
    {
        let outbox = sim.fifo::<Packet>();
        sim.add_module(Rc::new(OutputHandshake::with_corner(
            loc,
            sched_corner,
            pid as u32,
            rcv,
            outbox.clone(),
            from_scheduler,
        )));
        outboxes.push(outbox);
        outbox_ports.push(pid as u32);
    }
    let uplink = if let Some(ref tracer) = tracer {
        Rc::new(Uplink::with_ports_and_tracer(outboxes, mesh.clone(), node, outbox_ports, tracer.clone()))
    } else {
        Rc::new(Uplink::with_ports(outboxes, mesh.clone(), node, outbox_ports))
    };
    sim.add_module(uplink);
}

/// Like [`place_group`], but wires a cross-chip **ingress** whose forward
/// (egress) ports take their target *`Location`* from a shared [`TargetCache`]
/// the node's [`Demux`] seeds from the [`ChannelMessageBody::StreamTarget`]
/// header the upstream egress prepends — so the onward location never rides a
/// scheduler `Request`/`Response` round trip (the head-of-line block this
/// removes). Each forward port *still* issues a resolution `Request` (to
/// `sched_corner`), used purely as a **readiness gate**: it promotes the
/// target's config and its `Response` confirms the target is live before any
/// data is forwarded. Because the port reads its target gpid from the group's
/// own `targets` table, that `Request` is issued proactively at config time,
/// overlapping readiness resolution with the cross-chip data latency. The input
/// side is unchanged (an `InputHandshake` per port).
#[allow(clippy::too_many_arguments)]
pub(crate) fn place_group_static_ingress(
    sim: &mut Simulation,
    mesh: &Rc<Mesh>,
    sched_corner: Location,
    loc: Location,
    recvs: Layer,
    sends: Layer,
    id: Rc<RefCell<Option<StreamID>>>,
    targets: Rc<RefCell<[Option<GlobalPortID>; NUM_PORTS]>>,
    tracer: Option<Rc<Tracer>>,
) {
    let node = mesh.node_index(loc.x as usize, loc.y as usize);
    let n = recvs.len();

    let target_cache: TargetCache = Rc::new(RefCell::new(HashMap::new()));
    let input_requests: Vec<Rc<Fifo<Packet>>> = (0..n).map(|_| sim.fifo::<Packet>()).collect();
    let output_responses: Vec<Rc<Fifo<Packet>>> = (0..n).map(|_| sim.fifo::<Packet>()).collect();
    let mut node_deliver = mesh.deliver_vcs(node);
    node_deliver.push(mesh.deliver_ctrl(node));
    sim.add_module(Rc::new(Demux::with_target_cache(
        node_deliver,
        recvs,
        input_requests.clone(),
        output_responses.clone(),
        target_cache.clone(),
    )));

    let mut outboxes: Vec<Rc<Fifo<Packet>>> = Vec::new();
    let mut outbox_ports: Vec<u32> = Vec::new();
    for (pid, requests_in) in input_requests.into_iter().enumerate() {
        let outbox = sim.fifo::<Packet>();
        sim.add_module(Rc::new(InputHandshake::new(
            loc,
            pid as u32,
            id.clone(),
            requests_in,
            outbox.clone(),
        )));
        outboxes.push(outbox);
        outbox_ports.push(pid as u32);
    }
    for (pid, (rcv, from_scheduler)) in sends
        .into_iter()
        .zip(output_responses.into_iter())
        .enumerate()
    {
        let outbox = sim.fifo::<Packet>();
        sim.add_module(Rc::new(OutputHandshake::readiness_gated(
            loc,
            sched_corner,
            pid as u32,
            rcv,
            outbox.clone(),
            from_scheduler,
            target_cache.clone(),
            targets.clone(),
        )));
        outboxes.push(outbox);
        outbox_ports.push(pid as u32);
    }
    let uplink = if let Some(ref tracer) = tracer {
        Rc::new(Uplink::with_ports_and_tracer(outboxes, mesh.clone(), node, outbox_ports, tracer.clone()))
    } else {
        Rc::new(Uplink::with_ports(outboxes, mesh.clone(), node, outbox_ports))
    };
    sim.add_module(uplink);
}

pub struct Fabric {
    pub mesh: Rc<Mesh>,
    pub cu_scheduler: Rc<AnyScheduler>,
    pub pmu_scheduler: Rc<AnyScheduler>,
    pub mmu_scheduler: Rc<AnyScheduler>,
    pub io_scheduler: Rc<AnyScheduler>,
    pub tracer: Option<Rc<Tracer>>,
}

impl Fabric {
    /// Build the mesh and the CU/PMU/MMU/IO schedulers (sized from
    /// `params.rs`'s resource grids) inside `sim`, plus the fixed wiring at
    /// node `(0,0)`. Call [`Self::place`] for each group, then [`Self::start`].
    ///
    /// If `HWSIM_ELASTICY_TRACE` environment variable is set, enables tracing.
    pub fn build(sim: &mut Simulation, mesh_width: usize, mesh_height: usize) -> Fabric {
        use super::params::{
            NUM_IO_X, NUM_IO_Y, NUM_MMUS_X, NUM_MMUS_Y, NUM_PMUS_X, NUM_PMUS_Y, NUM_SCALAR_PCUS_X,
            NUM_SCALAR_PCUS_Y,
        };
        Self::build_with_grids(
            sim,
            mesh_width,
            mesh_height,
            Grid::new(NUM_IO_X, NUM_IO_Y),
            Grid::new(NUM_SCALAR_PCUS_X, NUM_SCALAR_PCUS_Y),
            Grid::new(NUM_MMUS_X, NUM_MMUS_Y),
            Grid::new(NUM_PMUS_X, NUM_PMUS_Y),
        )
    }

    /// Same as [`Self::build`], but with explicit per-class scheduler
    /// resource grids instead of `params.rs`'s compile-time-fixed ones.
    /// `SchedulerCore::write_config`'s `ready` path (and its later lazy
    /// resolution on first `Request`) both bottleneck on `grid.loc_to_idx`
    /// (`super::scheduler::SchedulerCore::enqueue_ready`) succeeding for a
    /// config's `placement` -- a placement outside the grid silently never
    /// dispatches. The real BSV `ModernHeteroSystem` scatters its per-class
    /// units across a much larger mesh than any single `params.rs` grid here
    /// (e.g. `HETERO_IC_WIDTH`/`HEIGHT` = 9x10 at `GRID_N=4`, with per-class
    /// unit counts like `NUM_IO = 3*GRID_N`), so programs authored against it
    /// need correspondingly larger grids -- this lets a caller supply them
    /// without changing every other `Fabric::build` call site's behavior.
    pub fn build_with_grids(
        sim: &mut Simulation,
        mesh_width: usize,
        mesh_height: usize,
        io_grid: Grid,
        cu_grid: Grid,
        mmu_grid: Grid,
        pmu_grid: Grid,
    ) -> Fabric {
        Self::build_with_grids_traced(
            sim,
            mesh_width,
            mesh_height,
            io_grid,
            cu_grid,
            mmu_grid,
            pmu_grid,
            None,
        )
    }

    /// Same as [`Self::build_with_grids`], but records every packet the mesh
    /// delivers into `tracer` (see [`crate::trace`]) -- for debugging stalls/
    /// deadlocks without changing any other call site's behavior.
    pub fn build_traced_with_grids(
        sim: &mut Simulation,
        mesh_width: usize,
        mesh_height: usize,
        io_grid: Grid,
        cu_grid: Grid,
        mmu_grid: Grid,
        pmu_grid: Grid,
        tracer: Rc<Tracer>,
    ) -> Fabric {
        Self::build_with_grids_traced(
            sim,
            mesh_width,
            mesh_height,
            io_grid,
            cu_grid,
            mmu_grid,
            pmu_grid,
            Some(tracer),
        )
    }

    /// Same as [`Self::build_with_grids`], but with optional tracing.
    /// Checks `HWSIM_ELASTICY_TRACE` env var to decide whether to enable tracing.
    pub fn build_with_grids_auto_traced(
        sim: &mut Simulation,
        mesh_width: usize,
        mesh_height: usize,
        io_grid: Grid,
        cu_grid: Grid,
        mmu_grid: Grid,
        pmu_grid: Grid,
    ) -> Fabric {
        let tracer = if super::trace::tracing_enabled() {
            Some(Tracer::new())
        } else {
            None
        };
        Self::build_with_grids_traced(
            sim,
            mesh_width,
            mesh_height,
            io_grid,
            cu_grid,
            mmu_grid,
            pmu_grid,
            tracer,
        )
    }

    fn build_with_grids_traced(
        sim: &mut Simulation,
        mesh_width: usize,
        mesh_height: usize,
        io_grid: Grid,
        cu_grid: Grid,
        mmu_grid: Grid,
        pmu_grid: Grid,
        tracer: Option<Rc<Tracer>>,
    ) -> Fabric {
        let mesh = Mesh::build_with_tracer(sim, mesh_width, mesh_height, tracer.clone());
        let cu_scheduler = SchedulerCore::build(sim, cu_grid);
        let pmu_scheduler = SchedulerCore::build(sim, pmu_grid);
        let mmu_scheduler = SchedulerCore::build(sim, mmu_grid);
        let io_scheduler = SchedulerCore::build(sim, io_grid);
        for s in [&cu_scheduler, &pmu_scheduler, &mmu_scheduler, &io_scheduler] {
            let injector = Rc::new(SchedulerInjector::new(mesh.clone(), s.to_fabric.clone()));
            sim.add_module(injector);
        }

        let node0 = mesh.node_index(0, 0);
        let mut node0_deliver = mesh.deliver_vcs(node0);
        node0_deliver.push(mesh.deliver_ctrl(node0));
        sim.add_module(Rc::new(SchedulerIngress::new(
            node0_deliver,
            io_scheduler.clone(),
            cu_scheduler.clone(),
            mmu_scheduler.clone(),
            pmu_scheduler.clone(),
        )));
        let relay_outboxes = vec![
            io_scheduler.relay_out.clone(),
            cu_scheduler.relay_out.clone(),
            mmu_scheduler.relay_out.clone(),
            pmu_scheduler.relay_out.clone(),
        ];
        let uplink = if let Some(ref t) = tracer {
            Rc::new(Uplink::with_tracer(relay_outboxes, mesh.clone(), node0, t.clone()))
        } else {
            Rc::new(Uplink::new(relay_outboxes, mesh.clone(), node0))
        };
        sim.add_module(uplink);

        Fabric {
            mesh,
            cu_scheduler,
            pmu_scheduler,
            mmu_scheduler,
            io_scheduler,
            tracer,
        }
    }

    /// Wire a group's `recvs`/`sends` into the mesh at `loc`, one
    /// `OutputHandshake`/`InputHandshake` pair per port. `id` is the group's
    /// shared "currently configured `StreamID`" handle (the same one passed
    /// to its `Ingress`/`Egress`), so each port's `InputHandshake` always
    /// answers for whatever stream the group is actually running.
    pub fn place(
        &self,
        sim: &mut Simulation,
        loc: Location,
        recvs: Layer,
        sends: Layer,
        id: Rc<RefCell<Option<StreamID>>>,
    ) {
        place_group(
            sim,
            &self.mesh,
            Location { x: 0, y: 0 },
            loc,
            recvs,
            sends,
            id,
            self.tracer.clone(),
        );
    }

    /// Dispatch `cfg` to the scheduler matching its stream's `ComputeType`.
    /// If the config includes a placement location, registers the group with the mesh
    /// for deliver event tracing.
    pub fn dispatch(&self, cfg: ReconfigurableAnyConfig, ready: bool) {
        let sid = cfg.stream_id();

        // Register group with mesh if placement is known (enables deliver event recording)
        if let Some(placement) = cfg.placement() {
            self.mesh.register_group(placement, sid.id);
        }

        match sid.compute_type {
            ComputeType::PMU => self.pmu_scheduler.write_config(cfg, ready),
            ComputeType::MMU => self.mmu_scheduler.write_config(cfg, ready),
            ComputeType::IO | ComputeType::Stats => self.io_scheduler.write_config(cfg, ready),
            ComputeType::CU | ComputeType::MU => self.cu_scheduler.write_config(cfg, ready),
        }
    }

    /// Wire a placed group's own completion predicate into its scheduler's
    /// [`AnyScheduler::put_done`], freeing the resource once the group
    /// actually finishes -- mirroring BSV's per-unit `rule put_done_X; let
    /// done <- toGet(x.done).get(); scheduler.dones[i].put_done(); endrule`
    /// in `ModernHeteroSystem.bsv`. Without this, [`AnyScheduler::is_finished`]
    /// can never return true once anything has been dispatched: nothing else
    /// in this port clears a resource's busy bit.
    ///
    /// `is_done` is a level signal (`Module::eval`'s poll, not BSV's one-shot
    /// `done` FIFO), and a freshly-built, never-configured group reads as
    /// vacuously done (e.g. [`super::elements::MemoryUnit::all_outputs_end_token_dequeued`]
    /// with no config loaded yet). [`Self::put_done`] is therefore only
    /// called on a false -> true edge, never on the initial vacuous true —
    /// so a resource marked busy the instant its burst starts is never freed
    /// before the burst has actually landed and the group has done real work.
    pub fn wire_done(
        &self,
        sim: &mut Simulation,
        compute_type: ComputeType,
        loc: Location,
        is_done: impl Fn() -> bool + 'static,
    ) {
        let scheduler = match compute_type {
            ComputeType::PMU => &self.pmu_scheduler,
            ComputeType::MMU => &self.mmu_scheduler,
            ComputeType::IO | ComputeType::Stats => &self.io_scheduler,
            ComputeType::CU | ComputeType::MU => &self.cu_scheduler,
        };
        let Some(resource_idx) = scheduler.resource_index(loc) else {
            return;
        };
        sim.add_module(Rc::new(DoneRelay::new(
            scheduler.clone(),
            resource_idx,
            Box::new(is_done),
        )));
    }

    pub fn start(&self) {
        self.cu_scheduler.start();
        self.pmu_scheduler.start();
        self.mmu_scheduler.start();
        self.io_scheduler.start();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::elasticy::configs::{
        AccumulateConfig, BroadcastConfig, Opcode, PrinterConfig,
        ReconfigurableComputeUnitConfig as Cu, ReconfigurableMetaUnitConfig as Mu, UnaryMapConfig,
    };
    use crate::compiler::elasticy::groups::{ComputeDirect, ComputeDirectConfig};
    use crate::compiler::elasticy::params::NUM_PORTS;
    use crate::compiler::elasticy::types::{ChannelMessage, Data, GlobalPortID, StreamID, Tile};
    use bsv_runtime::Commit;

    /// Two `ComputeDirect` groups, placed at different mesh nodes and
    /// dispatched through the real `cu_scheduler` (priority queue +
    /// multi-fragment burst): group A processes one tile and forwards it to
    /// group B's port 0, resolved via a real round trip through the mesh to
    /// the scheduler and back, then routed entirely through the
    /// credit-gated mesh.
    #[test]
    fn two_groups_scheduled_and_routed_end_to_end() {
        let mut sim = Simulation::new();
        let fabric = Fabric::build(&mut sim, 4, 4);

        let group_a = ComputeDirect::build(&mut sim);
        let group_b = ComputeDirect::build(&mut sim);
        let loc_a = Location { x: 1, y: 0 };
        let loc_b = Location { x: 2, y: 0 };
        fabric.place(
            &mut sim,
            loc_a,
            group_a.recvs.clone(),
            group_a.sends.clone(),
            group_a.id.clone(),
        );
        fabric.place(
            &mut sim,
            loc_b,
            group_b.recvs.clone(),
            group_b.sends.clone(),
            group_b.id.clone(),
        );

        let sid_a = StreamID {
            id: 10,
            compute_type: ComputeType::CU,
        };
        let sid_b = StreamID {
            id: 20,
            compute_type: ComputeType::CU,
        };
        let gid_b0 = GlobalPortID { sid: sid_b, pid: 0 };

        let mut targets_a = [None; NUM_PORTS];
        targets_a[0] = Some(gid_b0);
        let mut bc_out = [None; NUM_PORTS];
        bc_out[0] = Some(0);

        fabric.dispatch(
            ReconfigurableAnyConfig::ComputeDirect(ComputeDirectConfig {
                id: sid_a,
                targets: targets_a,
                cu1: Some(Cu::UnaryMap(UnaryMapConfig {
                    opc: Opcode::Id,
                    input_idx: 0,
                    output_idx: 0,
                })),
                cu2: Some(Cu::Accum(AccumulateConfig {
                    opc: Opcode::AddBf16,
                    rank: 1,
                    init: 0,
                    input_idx: 0,
                    output_idx: 0,
                })),
                mu1: Some(Mu::Broadcast(BroadcastConfig {
                    input_idx: 0,
                    output_idx: bc_out,
                })),
                placement: Some(loc_a),
                order_index: 0,
            }),
            true,
        );
        fabric.dispatch(
            ReconfigurableAnyConfig::ComputeDirect(ComputeDirectConfig {
                id: sid_b,
                targets: [None; NUM_PORTS],
                cu1: Some(Cu::UnaryMap(UnaryMapConfig {
                    opc: Opcode::Id,
                    input_idx: 0,
                    output_idx: 0,
                })),
                cu2: Some(Cu::UnaryMap(UnaryMapConfig {
                    opc: Opcode::Id,
                    input_idx: 0,
                    output_idx: 0,
                })),
                mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
                placement: Some(loc_b),
                order_index: 0,
            }),
            true,
        );
        fabric.start();

        let cu = fabric.cu_scheduler.clone();
        let both_scheduled = sim.run_until(500, || {
            cu.try_resolve(sid_a).is_some() && cu.try_resolve(sid_b).is_some()
        });
        assert!(
            both_scheduled,
            "both configs should be dispatched (as multi-fragment bursts) within budget"
        );
        sim.run(100);

        let gid_a0 = GlobalPortID { sid: sid_a, pid: 0 };
        group_a.recvs[0].enq(ChannelMessage::data(
            Data::Tile(Tile::from_scalar(99)),
            1,
            1,
            0,
            gid_a0,
        ));
        group_a.recvs[0].commit();

        let log = group_b.printer_log.clone();
        let ok = sim.run_until(300, || !log.borrow().is_empty());
        assert!(
            ok,
            "group A's output should reach group B via the scheduler-relayed, mesh-routed path"
        );
        let entry = log.borrow()[0].clone();
        match &entry.body {
            crate::compiler::elasticy::types::ChannelMessageBody::Inner((Data::Tile(t), _, end, _)) => {
                assert_eq!(t.vals[0], 99);
                assert_eq!(*end, 1);
            }
            other => panic!("unexpected body: {other:?}"),
        }
    }

    /// Same round trip as [`two_groups_scheduled_and_routed_end_to_end`], but
    /// group A resolves group B's target from egress port 2, not port 0 —
    /// `targets_a[2] = gid_b0` where `gid_b0.pid == 0`. The `Response`'s
    /// `id.pid` is therefore the *target's* port (0), distinct from the
    /// requester's own egress-port index (2): if `Demux` ever regresses to
    /// routing `Response`s by `id.pid` instead of the echoed
    /// `requester_pid`, this reply lands on `OutputHandshake` #0 (which
    /// never asked for anything and silently drops it) while #2 — the one
    /// actually waiting — hangs forever, and this test times out.
    #[test]
    fn response_routes_to_the_requesters_port_even_when_it_differs_from_the_targets() {
        let mut sim = Simulation::new();
        let fabric = Fabric::build(&mut sim, 4, 4);

        let group_a = ComputeDirect::build(&mut sim);
        let group_b = ComputeDirect::build(&mut sim);
        let loc_a = Location { x: 1, y: 0 };
        let loc_b = Location { x: 2, y: 0 };
        fabric.place(
            &mut sim,
            loc_a,
            group_a.recvs.clone(),
            group_a.sends.clone(),
            group_a.id.clone(),
        );
        fabric.place(
            &mut sim,
            loc_b,
            group_b.recvs.clone(),
            group_b.sends.clone(),
            group_b.id.clone(),
        );

        let sid_a = StreamID {
            id: 11,
            compute_type: ComputeType::CU,
        };
        let sid_b = StreamID {
            id: 21,
            compute_type: ComputeType::CU,
        };
        let gid_b0 = GlobalPortID { sid: sid_b, pid: 0 };

        // Group A's egress port 2 (not 0) resolves and sends to group B's
        // port 0 — a deliberate index mismatch between requester and target.
        let mut targets_a = [None; NUM_PORTS];
        targets_a[2] = Some(gid_b0);
        let mut bc_out = [None; NUM_PORTS];
        bc_out[0] = Some(2);

        fabric.dispatch(
            ReconfigurableAnyConfig::ComputeDirect(ComputeDirectConfig {
                id: sid_a,
                targets: targets_a,
                cu1: Some(Cu::UnaryMap(UnaryMapConfig {
                    opc: Opcode::Id,
                    input_idx: 0,
                    output_idx: 0,
                })),
                cu2: Some(Cu::Accum(AccumulateConfig {
                    opc: Opcode::AddBf16,
                    rank: 1,
                    init: 0,
                    input_idx: 0,
                    output_idx: 0,
                })),
                mu1: Some(Mu::Broadcast(BroadcastConfig {
                    input_idx: 0,
                    output_idx: bc_out,
                })),
                placement: Some(loc_a),
                order_index: 0,
            }),
            true,
        );
        fabric.dispatch(
            ReconfigurableAnyConfig::ComputeDirect(ComputeDirectConfig {
                id: sid_b,
                targets: [None; NUM_PORTS],
                cu1: Some(Cu::UnaryMap(UnaryMapConfig {
                    opc: Opcode::Id,
                    input_idx: 0,
                    output_idx: 0,
                })),
                cu2: Some(Cu::UnaryMap(UnaryMapConfig {
                    opc: Opcode::Id,
                    input_idx: 0,
                    output_idx: 0,
                })),
                mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
                placement: Some(loc_b),
                order_index: 0,
            }),
            true,
        );
        fabric.start();

        let cu = fabric.cu_scheduler.clone();
        let both_scheduled = sim.run_until(500, || {
            cu.try_resolve(sid_a).is_some() && cu.try_resolve(sid_b).is_some()
        });
        assert!(
            both_scheduled,
            "both configs should be dispatched (as multi-fragment bursts) within budget"
        );
        sim.run(100);

        let gid_a0 = GlobalPortID { sid: sid_a, pid: 0 };
        group_a.recvs[0].enq(ChannelMessage::data(
            Data::Tile(Tile::from_scalar(42)),
            1,
            1,
            0,
            gid_a0,
        ));
        group_a.recvs[0].commit();

        let log = group_b.printer_log.clone();
        let ok = sim.run_until(300, || !log.borrow().is_empty());
        assert!(
            ok,
            "group A's egress port 2 should still resolve and forward to group B's port 0; \
             a Response misrouted by id.pid (the target's port) instead of requester_pid \
             would leave this hanging"
        );
        let entry = log.borrow()[0].clone();
        match &entry.body {
            crate::compiler::elasticy::types::ChannelMessageBody::Inner((Data::Tile(t), _, end, _)) => {
                assert_eq!(t.vals[0], 42);
                assert_eq!(*end, 1);
            }
            other => panic!("unexpected body: {other:?}"),
        }
    }

    /// An IO-class group's config is dispatched on `io_scheduler`, not
    /// `cu_scheduler` — proving the fourth scheduler is actually wired into
    /// the fabric's relay/injector/dispatch paths, not just constructed.
    #[test]
    fn io_class_group_dispatches_on_io_scheduler() {
        use crate::compiler::elasticy::configs::{ArLinearConfig, ReconfigurableIoUnitConfig};
        use crate::compiler::elasticy::groups::{Io3Meta, Io3MetaConfig};

        let mut sim = Simulation::new();
        let fabric = Fabric::build(&mut sim, 4, 4);
        let group = Io3Meta::build(&mut sim);
        // The IO scheduler's own resource grid is NUM_IO_X x NUM_IO_Y (2x1)
        // -- unlike CU/PMU/MMU's 4x4, only y=0 is valid, and x=0 is reserved
        // for scheduler control traffic, so (1,0) is the only legal choice.
        let loc = Location { x: 1, y: 0 };
        fabric.place(
            &mut sim,
            loc,
            group.recvs.clone(),
            group.sends.clone(),
            group.id.clone(),
        );

        let sid = StreamID {
            id: 30,
            compute_type: ComputeType::IO,
        };
        fabric.dispatch(
            ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
                id: sid,
                targets: [None; NUM_PORTS],
                io1: Some(ReconfigurableIoUnitConfig::ArLinear(ArLinearConfig {
                    output_idx: 0,
                    out_shape: {
                        let mut s = [0u32; 8];
                        s[0] = 2;
                        s
                    },
                    stride: {
                        let mut s = [0i64; 8];
                        s[0] = 1;
                        s
                    },
                    ragged: [false; 8],
                    ragged_extents: Default::default(),
                })),
                mu1: Some(Mu::Promote(crate::compiler::elasticy::configs::PromoteConfig {
                    input_idx: 0,
                    output_idx: 0,
                    rank: 255,
                })),
                mu2: Some(Mu::Promote(crate::compiler::elasticy::configs::PromoteConfig {
                    input_idx: 0,
                    output_idx: 0,
                    rank: 255,
                })),
                mu3: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
                placement: Some(loc),
                order_index: 0,
            }),
            true,
        );
        fabric.start();

        let cu_unresolved = fabric.cu_scheduler.try_resolve(sid).is_none();
        let g = group.clone();
        let ok = sim.run_until(2000, || g.is_done() && g.printer_log.borrow().len() == 2);
        assert!(
            ok,
            "IO group's AR_Linear addresses should reach its printer"
        );
        assert!(
            cu_unresolved,
            "sanity: CU scheduler never had this stream before dispatch"
        );
        assert!(
            fabric.io_scheduler.try_resolve(sid).is_some(),
            "stream resolved on the IO scheduler"
        );
        assert!(
            fabric.cu_scheduler.try_resolve(sid).is_none(),
            "and nowhere else"
        );
    }

    /// The response to a resolved request must reach the original requester
    /// directly from the resolved resource's node — not via a second hop
    /// through the scheduler's node `(0,0)`. This is the property that
    /// distinguishes a real BSV-shaped relay from a side-channel lookup.
    #[test]
    fn response_reaches_requester_without_a_second_hop_through_the_scheduler() {
        let mut sim = Simulation::new();
        let fabric = Fabric::build(&mut sim, 4, 4);

        let group_a = ComputeDirect::build(&mut sim);
        let group_b = ComputeDirect::build(&mut sim);
        let loc_a = Location { x: 1, y: 0 };
        let loc_b = Location { x: 3, y: 3 }; // far corner: any (0,0) detour would be observable in hop count
        fabric.place(
            &mut sim,
            loc_a,
            group_a.recvs.clone(),
            group_a.sends.clone(),
            group_a.id.clone(),
        );
        fabric.place(
            &mut sim,
            loc_b,
            group_b.recvs.clone(),
            group_b.sends.clone(),
            group_b.id.clone(),
        );

        let sid_a = StreamID {
            id: 40,
            compute_type: ComputeType::CU,
        };
        let sid_b = StreamID {
            id: 41,
            compute_type: ComputeType::CU,
        };
        let gid_b0 = GlobalPortID { sid: sid_b, pid: 0 };
        let mut targets_a = [None; NUM_PORTS];
        targets_a[0] = Some(gid_b0);
        let mut bc_out = [None; NUM_PORTS];
        bc_out[0] = Some(0);

        fabric.dispatch(
            ReconfigurableAnyConfig::ComputeDirect(ComputeDirectConfig {
                id: sid_a,
                targets: targets_a,
                cu1: Some(Cu::UnaryMap(UnaryMapConfig {
                    opc: Opcode::Id,
                    input_idx: 0,
                    output_idx: 0,
                })),
                cu2: Some(Cu::Accum(AccumulateConfig {
                    opc: Opcode::AddBf16,
                    rank: 1,
                    init: 0,
                    input_idx: 0,
                    output_idx: 0,
                })),
                mu1: Some(Mu::Broadcast(BroadcastConfig {
                    input_idx: 0,
                    output_idx: bc_out,
                })),
                placement: Some(loc_a),
                order_index: 0,
            }),
            true,
        );
        fabric.dispatch(
            ReconfigurableAnyConfig::ComputeDirect(ComputeDirectConfig {
                id: sid_b,
                targets: [None; NUM_PORTS],
                cu1: Some(Cu::UnaryMap(UnaryMapConfig {
                    opc: Opcode::Id,
                    input_idx: 0,
                    output_idx: 0,
                })),
                cu2: Some(Cu::UnaryMap(UnaryMapConfig {
                    opc: Opcode::Id,
                    input_idx: 0,
                    output_idx: 0,
                })),
                mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
                placement: Some(loc_b),
                order_index: 0,
            }),
            true,
        );
        fabric.start();

        let cu = fabric.cu_scheduler.clone();
        let both_scheduled = sim.run_until(500, || {
            cu.try_resolve(sid_a).is_some() && cu.try_resolve(sid_b).is_some()
        });
        assert!(both_scheduled);
        sim.run(100);

        // Node (0,0)'s own control-lane delivery queue legitimately sees
        // Requests (that's how SchedulerIngress receives them) but must
        // never see a Response (or anything else): the response goes
        // resource -> requester directly, with no second hop back through
        // the scheduler. Ordinary per-port data lanes should see nothing at
        // all at (0,0) -- Requests land on the reserved control lane instead
        // (see `Mesh::vc_of`), precisely to avoid aliasing a data pid.
        let node0 = fabric.mesh.node_index(0, 0);
        let deliver0 = fabric.mesh.deliver_vcs(node0);
        let deliver0_ctrl = fabric.mesh.deliver_ctrl(node0);

        let gid_a0 = GlobalPortID { sid: sid_a, pid: 0 };
        group_a.recvs[0].enq(ChannelMessage::data(
            Data::Tile(Tile::from_scalar(7)),
            1,
            1,
            0,
            gid_a0,
        ));
        group_a.recvs[0].commit();

        let log = group_b.printer_log.clone();
        let mut node0_ever_had_a_non_request_delivery = false;
        for _ in 0..300 {
            for buf in deliver0.iter().chain(std::iter::once(&deliver0_ctrl)) {
                if buf.not_empty() {
                    let pkt = buf.first();
                    if !matches!(pkt.msg.body, ChannelMessageBody::Request { .. }) {
                        node0_ever_had_a_non_request_delivery = true;
                    }
                }
            }
            if !log.borrow().is_empty() {
                break;
            }
            sim.run(1);
        }
        assert!(
            !log.borrow().is_empty(),
            "group B should have received the resolved data"
        );
        assert!(
            !node0_ever_had_a_non_request_delivery,
            "node (0,0) should only ever see Requests arriving, never Response packets delivered back to it mid-resolution"
        );
    }

    /// Verify that inject events are recorded when tracing is enabled.
    #[test]
    fn inject_events_are_recorded_when_tracing_enabled() {
        use crate::compiler::elasticy::trace::Tracer;

        let mut sim = Simulation::new();
        let tracer = Tracer::new();
        let fabric = Fabric::build_traced_with_grids(
            &mut sim,
            4,
            4,
            Grid::new(2, 1),
            Grid::new(4, 4),
            Grid::new(4, 4),
            Grid::new(4, 4),
            tracer.clone(),
        );

        let group_a = ComputeDirect::build(&mut sim);
        let group_b = ComputeDirect::build(&mut sim);
        let loc_a = Location { x: 1, y: 0 };
        let loc_b = Location { x: 2, y: 0 };
        fabric.place(
            &mut sim,
            loc_a,
            group_a.recvs.clone(),
            group_a.sends.clone(),
            group_a.id.clone(),
        );
        fabric.place(
            &mut sim,
            loc_b,
            group_b.recvs.clone(),
            group_b.sends.clone(),
            group_b.id.clone(),
        );

        let sid_a = StreamID {
            id: 50,
            compute_type: ComputeType::CU,
        };
        let sid_b = StreamID {
            id: 51,
            compute_type: ComputeType::CU,
        };
        let gid_b0 = GlobalPortID { sid: sid_b, pid: 0 };

        let mut targets_a = [None; NUM_PORTS];
        targets_a[0] = Some(gid_b0);
        let mut bc_out = [None; NUM_PORTS];
        bc_out[0] = Some(0);

        fabric.dispatch(
            ReconfigurableAnyConfig::ComputeDirect(ComputeDirectConfig {
                id: sid_a,
                targets: targets_a,
                cu1: Some(Cu::UnaryMap(UnaryMapConfig {
                    opc: Opcode::Id,
                    input_idx: 0,
                    output_idx: 0,
                })),
                cu2: Some(Cu::Accum(AccumulateConfig {
                    opc: Opcode::AddBf16,
                    rank: 1,
                    init: 0,
                    input_idx: 0,
                    output_idx: 0,
                })),
                mu1: Some(Mu::Broadcast(BroadcastConfig {
                    input_idx: 0,
                    output_idx: bc_out,
                })),
                placement: Some(loc_a),
                order_index: 0,
            }),
            true,
        );
        fabric.dispatch(
            ReconfigurableAnyConfig::ComputeDirect(ComputeDirectConfig {
                id: sid_b,
                targets: [None; NUM_PORTS],
                cu1: Some(Cu::UnaryMap(UnaryMapConfig {
                    opc: Opcode::Id,
                    input_idx: 0,
                    output_idx: 0,
                })),
                cu2: Some(Cu::UnaryMap(UnaryMapConfig {
                    opc: Opcode::Id,
                    input_idx: 0,
                    output_idx: 0,
                })),
                mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
                placement: Some(loc_b),
                order_index: 0,
            }),
            true,
        );
        fabric.start();

        let cu = fabric.cu_scheduler.clone();
        let both_scheduled = sim.run_until(500, || {
            cu.try_resolve(sid_a).is_some() && cu.try_resolve(sid_b).is_some()
        });
        assert!(both_scheduled);
        sim.run(100);

        let gid_a0 = GlobalPortID { sid: sid_a, pid: 0 };
        group_a.recvs[0].enq(ChannelMessage::data(
            Data::Tile(Tile::from_scalar(42)),
            1,
            1,
            0,
            gid_a0,
        ));
        group_a.recvs[0].commit();

        let log = group_b.printer_log.clone();
        let ok = sim.run_until(300, || !log.borrow().is_empty());
        assert!(ok, "group A's output should reach group B via mesh-routed path");

        // Verify that inject events were recorded by the tracer
        let injections = tracer.injections();
        assert!(
            !injections.is_empty(),
            "tracer should have recorded at least one inject event"
        );

        // At least one inject event should have src_group matching sid_a.id or sid_b.id
        let has_sid_a = injections.iter().any(|e| e.src_group == sid_a.id);
        let has_sid_b = injections.iter().any(|e| e.src_group == sid_b.id);
        assert!(
            has_sid_a || has_sid_b,
            "tracer should have recorded inject events from stream IDs 50 or 51, got: {:?}",
            injections.iter().map(|e| e.src_group).collect::<Vec<_>>()
        );
    }
}

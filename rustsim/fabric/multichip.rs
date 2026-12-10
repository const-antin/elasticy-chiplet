//! Multi-chip system harness (`src/System/MultiChipSystem.bsv`).
//!
//! Lays a `chips_x x chips_y` grid of per-chip fabrics into one shared,
//! chip-aware [`Mesh`] (credit-less chip boundaries — see
//! [`crate::interconnect`]). Each chip owns its **own** set of four
//! `SchedulerCore`s wired to its corner node `(cx*chip_w, cy*chip_h)`, so all
//! configuration and handshake control traffic stays on-chip; only data
//! crosses a boundary, and only over the credit-less link.
//!
//! Usage mirrors [`crate::compiler::fabric::Fabric`]:
//! - [`MultiChipSystem::place`] wires an ordinary group at an absolute
//!   location; its egress `OutputHandshake`s resolve targets through its own
//!   chip's scheduler corner.
//! - [`MultiChipSystem::place_egress`] wires a static [`EgressForwarder`]
//!   (no `OutputHandshake`; forwards to a fixed cross-chip location).
//! - [`MultiChipSystem::dispatch`] routes each config to the scheduler of the
//!   chip that owns its `placement` (`chip_of(placement)`).

use super::configs::{ReconfigurableAnyConfig, SchedulableConfig};
use super::fabric::{
    place_group, place_group_static_ingress, AnyScheduler, Demux, DoneRelay, SchedulerIngress,
    SchedulerInjector, Uplink,
};
use super::groups::adapters::Layer;
use super::groups::EgressForwarder;
use super::handshake::InputHandshake;
use super::interconnect::{LinkModel, Mesh, Packet};
use super::params::NUM_PORTS;
use super::scheduler::SchedulerCore;
use super::topology::ChipTopology;
use super::trace::Tracer;
use super::types::{ComputeType, GlobalPortID, Grid, Location, StreamID};
use bsv_runtime::{Fifo, Simulation};
use std::cell::RefCell;
use std::rc::Rc;

/// The four per-chip schedulers.
struct ChipSchedulers {
    io: Rc<AnyScheduler>,
    cu: Rc<AnyScheduler>,
    mmu: Rc<AnyScheduler>,
    pmu: Rc<AnyScheduler>,
}

pub struct MultiChipSystem {
    pub mesh: Rc<Mesh>,
    pub topo: ChipTopology,
    chips: Vec<ChipSchedulers>,
}

impl MultiChipSystem {
    /// Build the chip-aware mesh and, per chip, the four schedulers plus their
    /// corner wiring (injector / ingress / uplink). `link` selects the
    /// cross-chip [`LinkModel`] (defaults to ideal).
    pub fn build(
        sim: &mut Simulation,
        topo: ChipTopology,
        link: Option<Rc<dyn LinkModel>>,
    ) -> MultiChipSystem {
        Self::build_traced(sim, topo, link, None)
    }

    pub fn build_traced(
        sim: &mut Simulation,
        topo: ChipTopology,
        link: Option<Rc<dyn LinkModel>>,
        tracer: Option<Rc<Tracer>>,
    ) -> MultiChipSystem {
        let mesh = Mesh::build_multichip(sim, topo, link, tracer);

        let mut chips = Vec::with_capacity(topo.num_chips());
        for chip in 0..topo.num_chips() {
            let origin = topo.chip_origin(chip);
            let (ox, oy) = (origin.x as usize, origin.y as usize);
            // Each per-chip scheduler grid spans the whole chip window in the
            // shared absolute coordinate space, so any placement on the chip
            // resolves (like the single-chip examples' full-mesh grids).
            let grid = Grid::with_origin(topo.chip_w(), topo.chip_h(), ox, oy);
            let io = SchedulerCore::build(sim, grid);
            let cu = SchedulerCore::build(sim, grid);
            let mmu = SchedulerCore::build(sim, grid);
            let pmu = SchedulerCore::build(sim, grid);

            for s in [&io, &cu, &mmu, &pmu] {
                sim.add_module(Rc::new(SchedulerInjector::new(
                    mesh.clone(),
                    s.to_fabric.clone(),
                )));
            }

            let corner = mesh.node_index(ox, oy);
            let mut corner_deliver = mesh.deliver_vcs(corner);
            corner_deliver.push(mesh.deliver_ctrl(corner));
            sim.add_module(Rc::new(SchedulerIngress::new(
                corner_deliver,
                io.clone(),
                cu.clone(),
                mmu.clone(),
                pmu.clone(),
            )));
            sim.add_module(Rc::new(Uplink::new(
                vec![
                    io.relay_out.clone(),
                    cu.relay_out.clone(),
                    mmu.relay_out.clone(),
                    pmu.relay_out.clone(),
                ],
                mesh.clone(),
                corner,
            )));

            chips.push(ChipSchedulers { io, cu, mmu, pmu });
        }

        MultiChipSystem { mesh, topo, chips }
    }

    fn scheduler(&self, chip: usize, ct: ComputeType) -> &Rc<AnyScheduler> {
        let c = &self.chips[chip];
        match ct {
            ComputeType::PMU => &c.pmu,
            ComputeType::MMU => &c.mmu,
            ComputeType::IO | ComputeType::Stats => &c.io,
            ComputeType::CU | ComputeType::MU => &c.cu,
        }
    }

    /// The scheduler that resolves streams for tests/observability.
    pub fn scheduler_for(&self, chip: usize, ct: ComputeType) -> Rc<AnyScheduler> {
        self.scheduler(chip, ct).clone()
    }

    /// Wire an ordinary group at `loc`. Its egress `OutputHandshake`s address
    /// resolution requests to `loc`'s own chip corner.
    pub fn place(
        &self,
        sim: &mut Simulation,
        loc: Location,
        recvs: Layer,
        sends: Layer,
        id: Rc<RefCell<Option<StreamID>>>,
    ) {
        let corner = self.topo.sched_corner_of(loc);
        place_group(sim, &self.mesh, corner, loc, recvs, sends, id, None);
    }

    /// Wire a cross-chip **ingress** at `loc` whose forward ports take their
    /// target *location* from the [`ChannelMessageBody::StreamTarget`] header
    /// the upstream [`EgressForwarder`] prepends (via its `forward_target`
    /// config), rather than from a scheduler `Request`/`Response` round trip —
    /// removing the head-of-line block a normal [`Self::place`]d ingress
    /// suffers while its onward location is being resolved. Each forward port
    /// still issues a resolution `Request` (to this chip's corner) as a
    /// readiness gate — promoting the target's config and confirming it is live
    /// before forwarding — but does so proactively from `targets` at config
    /// time, so it overlaps the cross-chip latency instead of stalling
    /// first-data. `targets` is the group's own per-port target table (e.g.
    /// [`super::groups::Pmu3MetaCompute::targets_handle`]). A plain
    /// [`Self::place`] still works for the legacy (fully handshake-resolved)
    /// path.
    pub fn place_ingress(
        &self,
        sim: &mut Simulation,
        loc: Location,
        recvs: Layer,
        sends: Layer,
        id: Rc<RefCell<Option<StreamID>>>,
        targets: Rc<RefCell<[Option<GlobalPortID>; NUM_PORTS]>>,
    ) {
        let corner = self.topo.sched_corner_of(loc);
        place_group_static_ingress(sim, &self.mesh, corner, loc, recvs, sends, id, targets, None);
    }

    /// Wire a static [`EgressForwarder`] at `loc`: ordinary input side (Demux +
    /// per-port `InputHandshake`, so a local source can resolve it), but a
    /// handshake-free output that injects its re-addressed packets straight
    /// onto the mesh toward their fixed cross-chip destination.
    pub fn place_egress(&self, sim: &mut Simulation, loc: Location, egress: &Rc<EgressForwarder>) {
        let node = self.mesh.node_index(loc.x as usize, loc.y as usize);
        let n = egress.recvs.len();

        let input_requests: Vec<Rc<Fifo<Packet>>> = (0..n).map(|_| sim.fifo::<Packet>()).collect();
        let mut node_deliver = self.mesh.deliver_vcs(node);
        node_deliver.push(self.mesh.deliver_ctrl(node));
        sim.add_module(Rc::new(Demux::new(
            node_deliver,
            egress.recvs.clone(),
            input_requests.clone(),
            Vec::new(), // no OutputHandshake => no Response routing
        )));

        let mut outboxes: Vec<Rc<Fifo<Packet>>> = Vec::new();
        for (pid, requests_in) in input_requests.into_iter().enumerate() {
            let outbox = sim.fifo::<Packet>();
            sim.add_module(Rc::new(InputHandshake::new(
                loc,
                pid as u32,
                egress.id.clone(),
                requests_in,
                outbox.clone(),
            )));
            outboxes.push(outbox);
        }
        // The static-forward path shares the node's single injection slot with
        // the InputHandshake responses (one serviced per cycle).
        outboxes.push(egress.outbox.clone());
        sim.add_module(Rc::new(Uplink::new(outboxes, self.mesh.clone(), node)));
    }

    /// Dispatch `cfg` to the scheduler of the chip owning its `placement`,
    /// selected by the stream's `ComputeType`.
    pub fn dispatch(&self, cfg: ReconfigurableAnyConfig, ready: bool) {
        let placement = cfg
            .placement()
            .expect("multi-chip configs must carry a placement");
        let chip = self.topo.chip_of(placement);
        let ct = cfg.stream_id().compute_type;
        self.scheduler(chip, ct).write_config(cfg, ready);
    }

    /// Wire a placed unit's completion into its owning chip's scheduler (frees
    /// the resource once the unit finishes) — see [`crate::compiler::fabric::Fabric::wire_done`].
    pub fn wire_done(
        &self,
        sim: &mut Simulation,
        ct: ComputeType,
        loc: Location,
        is_done: impl Fn() -> bool + 'static,
    ) {
        let chip = self.topo.chip_of(loc);
        let scheduler = self.scheduler(chip, ct).clone();
        let Some(resource_idx) = scheduler.resource_index(loc) else {
            return;
        };
        sim.add_module(Rc::new(DoneRelay::new(
            scheduler,
            resource_idx,
            Box::new(is_done),
        )));
    }

    pub fn start(&self) {
        for c in &self.chips {
            c.io.start();
            c.cu.start();
            c.mmu.start();
            c.pmu.start();
        }
    }

    /// True once every chip's schedulers are idle and drained.
    pub fn is_finished(&self) -> bool {
        self.chips.iter().all(|c| {
            c.io.is_finished() && c.cu.is_finished() && c.mmu.is_finished() && c.pmu.is_finished()
        })
    }
}

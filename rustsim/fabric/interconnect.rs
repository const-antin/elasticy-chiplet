//! On-chip credit-based virtual-channel interconnect (`src/Interconnect/`).
//!
//! Ports `Interconnect.bsv` + `VCInterconnect.bsv`: a packet-switched 2D mesh
//! with XY dimension-order routing (X first, then Y), [`super::params::NUM_VC`]
//! independent virtual channels per directed link (one per logical port, since
//! BSV ties `VCID` to `NUM_PORTS`), and per-VC credit-based flow control —
//! each node tracks, per outbound direction and VC, its own belief of how much
//! room the downstream buffer has (`InputUnit`'s `credit_reg`), decremented on
//! send and incremented only once the downstream side frees a slot. That
//! increment is staged through a [`bsv_runtime::Reg`] rather than applied
//! immediately, so it is never visible in the same cycle it was earned —
//! exactly the minimum one-hop latency a real credit-return wire has, and the
//! fidelity point that distinguishes this from a same-cycle "is downstream
//! empty" check. Each direction can carry up to 2 flits/cycle (`VCInterconnect`'s
//! dual lane): per node, per outbound direction, at most two distinct
//! `(in_port, vc)` candidates are admitted per cycle.
//!
//! Injection (`inject`) gives each node one lane PER OUT-PORT (see
//! [`NUM_OUT_PORTS`]), not one shared FIFO per node: a node emitting, say, a
//! self-loop token (targeting its own `Deliver`) and a data packet (targeting
//! a neighbor's `Dir`) in the same cycle can inject both, since each is
//! pre-sorted into its own lane the moment it's generated -- "throughput 1
//! per direction," matching a real per-direction crossbar, rather than
//! capping the whole node at 1 injected packet/cycle regardless of which
//! direction each one actually wants (which otherwise starves whichever
//! port a fixed scan order services last -- see [`crate::fabric`]'s
//! `Uplink`, the per-node crossbar that sorts each group's ready per-port
//! outboxes into these lanes). Each lane is gated the same way as an
//! ordinary link, through its own per-out-port, per-VC "ext" credit --
//! except node `(0,0)`, which BSV exempts from credit gating entirely (the
//! preemption-unit multicast path). [`crate::fabric`] reserves `(0,0)` for
//! the four `SchedulerCore`s' control traffic, so this exemption is live: a
//! scheduler's relayed requests and the response leg back to it are never
//! blocked by ext-credit exhaustion, only by ordinary per-link credit once
//! they leave node `(0,0)`.
//! [`ChannelMessageBody::Divider`] messages are treated as BSV's credit-free
//! control tags (`Tag_Terminate`/`Tag_Unblock`): they never consume or return
//! a credit. Contention within one node is resolved deterministically
//! (lowest `in_port`, then lowest `vc`, wins a contested admission slot).
//!
//! `Request`/`Response` resolution traffic gets one further reserved VC
//! beyond the `NUM_VC` per-port data lanes (see [`VC_SLOTS`]) -- unlike real
//! BSV, where this traffic never touches `VCInterconnect` at all (it's a
//! separate FIFO-to-scheduler-then-broadcast path), this port keeps it on
//! the same mesh, so it still needs a lane that no data pid can alias.
//!
//! **Multi-chip.** [`Mesh::build_multichip`] spans a [`ChipTopology`]'s full
//! absolute coordinate space: every chip-boundary link is credit-less (no
//! credit flit ever crosses a boundary, mirroring BSV's `mkVCEdgeFifoLink`
//! bridging only the data edges) and every chip corner is ext-credit exempt
//! (each chip's own scheduler control traffic), exactly like node `(0,0)` in
//! a single-chip mesh. A [`LinkModel`] governs each boundary hop's extra
//! latency (delayed via [`Transit`]) and bandwidth (throttling how many VCs
//! a boundary admits per cycle) -- both default to zero-cost/unthrottled
//! ([`IdealLink`]) so a plain multi-chip mesh behaves like a single ideal
//! credit-less fabric; a single-chip [`Mesh::build`] never consults either.
//!
//! ## Backpressure audit (Rust vs BSV — where flow control is modelled)
//!
//! Every place this port applies backpressure on the cross-chip path, and how
//! it lines up with the BSV reference, so the two sims never model the same
//! backpressure twice or in two divergent ways:
//!
//! | Where | Rust | BSV (`elasticy_synthesis`) | Status |
//! |---|---|---|---|
//! | On-chip hop | per-VC credit, 1-cycle staged return ([`Self::credit`]) | `mkVCInputUnit`'s `credit_reg` | same mechanism |
//! | Boundary credit | **exempt** — no spend, no return ([`Self::crosses_boundary`] short-circuits both the send check and [`Self::credit_back`]) | `is_off_chip_target` / `off_chip_source` exempt both sides; credit edges unbridged in `mkVCEdgeFifoLink` | same (credit-*less*) |
//! | Boundary buffer | one finite receive window, [`CROSS_CHIP_LINK_DEPTH`] ([`Self::transit_room`] for a latency link; the receiver `in_bufs` slot for an ideal hop) | `mkVCEdgeFifoLink`'s `mkPipelineFIFOF` depth | same *kind* (bounded receive FIFO); depth is the one knob |
//! | Ingress absorb | unbounded `passthrough_buf` ([`super::elements::MemoryUnit`]) | unbounded PMU self-drain (passthrough `mkMemoryUnit`) | same — so the boundary window above never fills in normal flow |
//!
//! The load-bearing invariant: a chip boundary carries **no** credit-based
//! backpressure (that would be a *second*, finer mechanism BSV doesn't
//! bridge), and the ingress **never** backpressures the shared mesh (its
//! absorb is unbounded), so in normal operation no backpressure propagates
//! upstream across a boundary at all. The finite [`CROSS_CHIP_LINK_DEPTH`]
//! window is purely a memory bound for a stalled receiver — and the single
//! well-defined point where an explicit, coarse backpressure signal (a future
//! HBM-freeze / `Block`/`Unblock` control message) would begin to propagate
//! backwards. It is deliberately NOT conflated with [`INTERCONNECT_CREDIT_SLOTS`]
//! (the on-chip per-VC credit depth).

use super::params::{CROSS_CHIP_LINK_DEPTH, INTERCONNECT_CREDIT_SLOTS, NUM_VC};
use super::topology::ChipTopology;
use super::trace::Tracer;
use super::types::{ChannelMessage, ChannelMessageBody, Grid, Location};
use bsv_runtime::{Fifo, Module, Reg, Simulation};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::rc::Rc;

/// A packet in flight: a message plus its physical destination.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Packet {
    pub msg: ChannelMessage,
    pub target: Location,
    /// `(source node, source out-port)`, stamped by [`Mesh`] when the packet is
    /// admitted out of its local injection lane. This is the Rust counterpart
    /// of BSV's `VCDataFlit.src_x/src_y` plus `vc` (which *is* the source's
    /// output port index): the destination needs it to send the credit back to
    /// the port that spent it.
    ///
    /// `None` until injection — every construction site outside the mesh leaves
    /// it unset.
    pub src: Option<(usize, usize)>,
}

/// A flit riding a cross-chip link's latency delay-line: it left the sender's
/// buffer at admission but only becomes visible in the receiver's input buffer
/// once `ready` cycles have elapsed (the [`LinkModel::latency`] the boundary
/// costs). `dst_buf` is the flat [`Mesh::in_bufs`] index it lands in.
#[derive(Clone, Debug)]
struct Transit {
    ready: u64,
    dst_buf: usize,
    pkt: Packet,
}

/// Bits in one whole tile (`SCALAR_W` per scalar, `TILE_SIZE_SQUARE` scalars
/// per tile) -- the unit [`LinkModel::link_width_bits`] compares against to
/// decide whether a boundary hop needs [`SerdesState`] beat-splitting at all.
fn tile_bits() -> u32 {
    super::params::SCALAR_W * super::params::TILE_SIZE_SQUARE as u32
}

/// A tile mid-serialization across a [`NarrowLink`]-style boundary: one
/// shared serializer per `(node, Dir)` hop (see [`Mesh::serdes`]) streams
/// `beats_remaining` more beats, one per cycle, before the whole tile is
/// handed to the ordinary [`Transit`] delay-line for its `latency` cycles of
/// final propagation delay -- decoupling "how long serialization takes" from
/// "how far away the other chip is" exactly like real hardware.
#[derive(Clone, Debug)]
struct SerdesState {
    pkt: Packet,
    dst_buf: usize,
    beats_remaining: u32,
    latency: u32,
}

/// Cross-chip link characteristics, consulted at every chip-boundary hop.
///
/// This is the forward-looking seam for modelling **hierarchical**
/// latency/bandwidth between chiplets: a boundary hop between chips `src` and
/// `dst` can cost more than an on-chip hop, and links closer in the hierarchy
/// (e.g. same package vs. across packages) can be faster/wider. The default
/// implementation ([`IdealLink`]) is a 0-extra-latency / infinite-bandwidth
/// link, so a plain multi-chip mesh behaves like the ideal credit-less fabric.
///
/// `latency` returns *additional* cycles a flit spends crossing the boundary
/// (0 = same as an on-chip hop). `bandwidth` returns the number of flits the
/// boundary link can carry per cycle (`u32::MAX` = unthrottled). Both are only
/// ever consulted for a hop [`Mesh`] has already determined crosses a chip
/// boundary -- callers must never apply them to an on-chip hop.
pub trait LinkModel {
    fn latency(&self, _src_chip: usize, _dst_chip: usize) -> u32 {
        0
    }
    fn bandwidth(&self, _src_chip: usize, _dst_chip: usize) -> u32 {
        u32::MAX
    }

    /// Physical link width in bits, if this link's bandwidth is limited by
    /// its wire width rather than (or in addition to) `bandwidth`'s
    /// flits/cycle throttle. `None` (default): no serialization is modeled,
    /// `bandwidth`/`latency` alone govern the hop, exactly as if this method
    /// didn't exist. `Some(w)` with `w < tile_bits()`: the hop needs
    /// `ceil(tile_bits()/w)` beats to carry one tile, streamed back-to-back
    /// over one shared serializer for this boundary hop (see
    /// [`SerdesState`]) -- the seam for modelling a real chiplet SerDes lane
    /// narrower than a tile, which `bandwidth` alone can't express (its
    /// floor is one *whole* tile/cycle). `Some(w)` with `w >= tile_bits()`
    /// behaves identically to `None`.
    fn link_width_bits(&self, _src_chip: usize, _dst_chip: usize) -> Option<u32> {
        None
    }
}

/// Default cross-chip link: no extra latency, unlimited bandwidth.
#[derive(Clone, Copy, Debug, Default)]
pub struct IdealLink;
impl LinkModel for IdealLink {}

/// A uniform cross-chip link: every boundary costs the same `latency` cycles
/// and carries the same `bandwidth` flits/cycle. `bandwidth == u32::MAX` is
/// unthrottled. Handy for latency-insensitivity / backpressure tests and as a
/// simple stand-in until a hierarchical (per-chip-distance) model is wired in.
#[derive(Clone, Copy, Debug)]
pub struct UniformLink {
    pub latency: u32,
    pub bandwidth: u32,
}
impl UniformLink {
    /// A link with `latency` extra cycles per boundary and unthrottled width.
    pub fn with_latency(latency: u32) -> Self {
        UniformLink {
            latency,
            bandwidth: u32::MAX,
        }
    }
}
impl LinkModel for UniformLink {
    fn latency(&self, _src_chip: usize, _dst_chip: usize) -> u32 {
        self.latency
    }
    fn bandwidth(&self, _src_chip: usize, _dst_chip: usize) -> u32 {
        self.bandwidth
    }
}

/// A cross-chip link narrower than a tile: every boundary costs `latency`
/// extra cycles (applied once per tile, after its last beat is sent) and can
/// carry only `width_bits` bits/cycle, so one tile takes
/// `ceil(tile_bits()/width_bits)` beats to fully cross (see [`SerdesState`]).
/// `width_bits >= tile_bits()` behaves exactly like [`UniformLink::with_latency`]
/// (no serialization needed -- one beat already carries the whole tile).
#[derive(Clone, Copy, Debug)]
pub struct NarrowLink {
    pub width_bits: u32,
    pub latency: u32,
}
impl LinkModel for NarrowLink {
    fn latency(&self, _src_chip: usize, _dst_chip: usize) -> u32 {
        self.latency
    }
    fn link_width_bits(&self, _src_chip: usize, _dst_chip: usize) -> Option<u32> {
        Some(self.width_bits)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Dir {
    PlusX,
    MinusX,
    PlusY,
    MinusY,
}
impl Dir {
    fn opposite(self) -> Dir {
        match self {
            Dir::PlusX => Dir::MinusX,
            Dir::MinusX => Dir::PlusX,
            Dir::PlusY => Dir::MinusY,
            Dir::MinusY => Dir::PlusY,
        }
    }
    fn delta(self) -> (i32, i32) {
        match self {
            Dir::PlusX => (1, 0),
            Dir::MinusX => (-1, 0),
            Dir::PlusY => (0, 1),
            Dir::MinusY => (0, -1),
        }
    }
    fn idx(self) -> usize {
        match self {
            Dir::PlusX => 0,
            Dir::MinusX => 1,
            Dir::PlusY => 2,
            Dir::MinusY => 3,
        }
    }
}

/// A node's 5 output ports: 4 mesh directions plus local `Deliver`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum OutPort {
    Dir(Dir),
    Deliver,
}
const OUT_PORTS: [OutPort; 5] = [
    OutPort::Dir(Dir::PlusX),
    OutPort::Dir(Dir::MinusX),
    OutPort::Dir(Dir::PlusY),
    OutPort::Dir(Dir::MinusY),
    OutPort::Deliver,
];
impl OutPort {
    /// Index into [`Mesh::inject`]'s per-node lanes and [`InPort::Ext`]'s
    /// sub-lane numbering -- matches [`OUT_PORTS`]'s declaration order.
    fn idx(self) -> usize {
        match self {
            OutPort::Dir(d) => d.idx(),
            OutPort::Deliver => 4,
        }
    }
}

/// Number of out-ports -- also the number of per-node local-injection lanes
/// ([`Mesh::inject`]) and `Ext` in-port sub-lanes ([`InPort::Ext`]). `pub(crate)`
/// so [`crate::fabric`]'s `Uplink` can size its own per-cycle admission
/// tracking without a magic number.
pub(crate) const NUM_OUT_PORTS: usize = OUT_PORTS.len();

/// Number of in-ports: 4 mesh directions + [`NUM_OUT_PORTS`] `Ext` sub-lanes.
pub(crate) const NUM_IN_PORTS: usize = 4 + NUM_OUT_PORTS;

/// A node's in-ports: 4 mesh directions (data arrived from a neighbor in that
/// direction) plus [`NUM_OUT_PORTS`] `Ext` sub-lanes -- one per out-port a
/// locally-injected packet is headed toward (`Mesh::route`'s
/// classification). Splitting local injection this way, instead of one
/// shared `Ext` lane, makes it behave exactly like the four real
/// neighbor-facing in-ports from Phase 2's perspective: two locally-emitted
/// packets bound for DIFFERENT out-ports (e.g. a self-loop token targeting
/// `Deliver` and a data packet targeting `Dir(PlusY)`) can never queue
/// head-of-line behind each other, since they're staged in separate buffers
/// before Phase 2 ever inspects either one -- see [`crate::fabric`]'s
/// `Uplink`, which pre-sorts each ready outbox into the matching lane.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum InPort {
    Dir(Dir),
    Ext(OutPort),
}
const IN_PORTS: [InPort; NUM_IN_PORTS] = [
    InPort::Dir(Dir::PlusX),
    InPort::Dir(Dir::MinusX),
    InPort::Dir(Dir::PlusY),
    InPort::Dir(Dir::MinusY),
    InPort::Ext(OutPort::Dir(Dir::PlusX)),
    InPort::Ext(OutPort::Dir(Dir::MinusX)),
    InPort::Ext(OutPort::Dir(Dir::PlusY)),
    InPort::Ext(OutPort::Dir(Dir::MinusY)),
    InPort::Ext(OutPort::Deliver),
];
impl InPort {
    fn idx(self) -> usize {
        match self {
            InPort::Dir(d) => d.idx(),
            InPort::Ext(out) => 4 + out.idx(),
        }
    }
}

/// At most 2 flits admitted per (node, out_port) per cycle (dual lane).
const LANES: usize = 2;

/// Total per-node lanes: [`NUM_VC`] ordinary per-port data lanes (indexed by
/// a `GlobalPortID.pid`, one per logical port) plus one extra, reserved lane
/// for `Request`/`Response` resolution traffic (see [`Mesh::vc_of`]). Real
/// BSV doesn't share this problem at all -- `mkOutputHandshake`/
/// `mkInputHandshake` never touch `VCInterconnect`; resolution goes
/// `request_to_scheduler` FIFO -> central `Scheduler` -> `Broadcast_1toN`,
/// a completely separate structure from the per-port VC mesh data rides on.
/// This port keeps resolution traffic on the *same* mesh (routing it through
/// `Dir`/`Deliver` like any other packet is much simpler than modelling a
/// second physical network), but it still needs a lane of its own: a
/// `Response`'s `id.pid` names the *original target's* port, not any queue
/// that exists at the response's own destination, and BSV's ingress/egress
/// ports at a given node share one numeric index (`VCInterconnect.bsv`
/// wires `input_units[y][x][p]`/`output_units[y][x][p]` from the same `p`) --
/// e.g. a `GemmNode` boundary's `a_input_idx` and `c_output_idx` are often
/// the same number. Keying a `Response`'s VC off *any* port-numbered field
/// (`id.pid` or `requester_pid`) would then alias with that node's own
/// same-numbered ingress data lane, recreating exactly the head-of-line
/// block the per-port split was meant to remove. Giving control traffic a
/// lane that's never aliased by a data pid sidesteps that regardless of
/// which port numbers a given config happens to reuse.
pub(crate) const VC_SLOTS: usize = NUM_VC + 1;

pub struct Mesh {
    grid: Grid,
    /// Flat `[node][in_port][vc]` input buffers, one per (node, port, VC).
    in_bufs: Vec<Rc<Fifo<Packet>>>,
    /// Flat `[node][dir][vc]`: `node`'s belief of free room in the matching
    /// input buffer of its neighbor in direction `dir`.
    credit: Vec<Rc<Reg<u32>>>,
    /// Flat `[node][out_port][vc]`: credit gating `inject`'s matching lane
    /// into that node's own `Ext(out_port)` input buffer -- one independent
    /// credit pool per out-port, mirroring [`Self::inject`]'s per-out-port
    /// split.
    ext_credit: Vec<Rc<Reg<u32>>>,
    /// Flat `[node][out_port]`: a node's local-injection lanes, one per
    /// out-port (see [`InPort::Ext`]) -- up to [`NUM_OUT_PORTS`] packets can
    /// be injected by one node in a single cycle, one per distinct out-port
    /// ("throughput 1 per direction"), instead of a single shared sink
    /// capping the whole node at 1 packet/cycle regardless of which
    /// direction each one actually wants. Use [`Self::inject_lane`] /
    /// [`Self::inject_toward`] rather than indexing this directly.
    pub inject: Vec<Rc<Fifo<Packet>>>,
    /// Flat `[node][vc]`: one dedicated delivery buffer per (node, VC), not
    /// one shared buffer per node. Real BSV gives every port its own credits
    /// and input buffer past the VC interconnect; collapsing them into one
    /// shared per-node buffer here would let a backpressured data port's
    /// packets occupy the *only* delivery slots at that node, head-of-line
    /// blocking completely unrelated traffic on other VCs -- including
    /// `Request`/`Response` control traffic, which must never be starved by
    /// a resource that's merely busy. Sized [`VC_SLOTS`], not [`NUM_VC`]:
    /// slots `0..NUM_VC` are "one queue per logical port" (matching the real
    /// per-port separation exactly, keyed by `GlobalPortID.pid`), and slot
    /// `NUM_VC` is the reserved control lane (see [`VC_SLOTS`]).
    deliver: Vec<Rc<Fifo<Packet>>>,
    /// Opt-in delivery trace (see [`crate::trace`]); `None` by default, so
    /// [`Self::build`] callers pay no cost.
    tracer: Option<Rc<Tracer>>,
    /// Multi-chip layout. `None` = single chip: only node `(0,0)` is
    /// ext-exempt and no boundary is credit-less (behaves exactly as before).
    /// `Some(topo)` = every chip corner is ext-exempt and every chip-boundary
    /// link is credit-less (the BSV `MultiChipSystem` protocol).
    topo: Option<ChipTopology>,
    /// Cross-chip link model, consulted at boundary hops for per-link
    /// `latency` (delay-line depth) and `bandwidth` (flits admitted per cycle).
    /// `None`/[`IdealLink`] = 0 extra latency, unthrottled (behaves as a plain
    /// credit-less boundary).
    link: Option<Rc<dyn LinkModel>>,
    /// Monotonic cycle counter, bumped once per [`Module::eval`], used to time
    /// the boundary delay-lines (`transit`).
    cycle: Cell<u64>,
    /// In-flight flits on cross-chip links, waiting out their `latency` before
    /// landing in the receiver's input buffer (see [`Transit`]). Empty unless a
    /// non-ideal [`LinkModel`] imposes latency.
    transit: RefCell<Vec<Transit>>,
    /// Flat `[node][dir]` -- one shared serializer per boundary hop, deliberately
    /// with **no VC dimension** (unlike `credit`/`ext_credit`): a real chiplet
    /// SerDes lane is one physical wire shared by every VC crossing that
    /// boundary, not one lane per VC. `Some` while a tile is mid-serialization
    /// (see [`SerdesState`]); `None` otherwise, including for every hop whose
    /// [`LinkModel::link_width_bits`] is `None` or `>= tile_bits()`.
    serdes: Vec<RefCell<Option<SerdesState>>>,
    /// Optional mapping from mesh location to group ID, used for recording
    /// deliver events with group destination info. Populated via `register_group`.
    location_to_group: RefCell<std::collections::HashMap<Location, u32>>,
}

impl Mesh {
    /// Build a `width` x `height` mesh inside `sim`, registering it as a
    /// module. Returns the `Mesh`; use `inject[node]` to drive it and
    /// [`Self::deliver_vcs`] to read what it delivers.
    pub fn build(sim: &mut Simulation, width: usize, height: usize) -> Rc<Mesh> {
        Self::build_with_tracer(sim, width, height, None)
    }

    /// Same as [`Self::build`], but records every delivered packet into
    /// `tracer` (see [`crate::trace`]).
    pub fn build_with_tracer(
        sim: &mut Simulation,
        width: usize,
        height: usize,
        tracer: Option<Rc<Tracer>>,
    ) -> Rc<Mesh> {
        let grid = Grid::new(width, height);
        let n = grid.len();
        let in_bufs: Vec<_> = (0..n * NUM_IN_PORTS * VC_SLOTS)
            .map(|_| sim.fifo_with_capacity::<Packet>(INTERCONNECT_CREDIT_SLOTS))
            .collect();
        let credit: Vec<_> = (0..n * 4 * VC_SLOTS)
            .map(|_| sim.reg(INTERCONNECT_CREDIT_SLOTS as u32))
            .collect();
        let ext_credit: Vec<_> = (0..n * NUM_OUT_PORTS * VC_SLOTS)
            .map(|_| sim.reg(INTERCONNECT_CREDIT_SLOTS as u32))
            .collect();
        let inject: Vec<_> = (0..n * NUM_OUT_PORTS)
            .map(|_| sim.fifo::<Packet>())
            .collect();
        // Ingress: exactly one deeper than the credit window, so everything
        // the network may have in flight toward this node can always land
        // and the link input buffers never stall transit traffic. See
        // `params::INGRESS_FIFO_DEPTH`.
        let deliver: Vec<_> = (0..n * VC_SLOTS)
            .map(|_| sim.fifo_with_capacity::<Packet>(super::params::ingress_fifo_depth()))
            .collect();
        let mesh = Rc::new(Mesh {
            grid,
            in_bufs,
            credit,
            ext_credit,
            inject,
            deliver,
            tracer,
            topo: None,
            link: None,
            cycle: Cell::new(0),
            transit: RefCell::new(Vec::new()),
            serdes: (0..n * 4).map(|_| RefCell::new(None)).collect(),
            location_to_group: RefCell::new(HashMap::new()),
        });
        sim.add_module(mesh.clone());
        mesh
    }

    /// Build a chip-aware mesh spanning `topo`'s full absolute coordinate
    /// space (`total_w x total_h`). Every chip-boundary link is credit-less
    /// (no credit flit ever crosses a boundary, mirroring BSV's
    /// `mkVCEdgeFifoLink` bridging only the data edges) and every chip corner
    /// is ext-credit exempt (each chip's own scheduler control traffic).
    /// `link` selects the cross-chip [`LinkModel`] (defaults to [`IdealLink`]).
    pub fn build_multichip(
        sim: &mut Simulation,
        topo: ChipTopology,
        link: Option<Rc<dyn LinkModel>>,
        tracer: Option<Rc<Tracer>>,
    ) -> Rc<Mesh> {
        let grid = Grid::new(topo.total_w(), topo.total_h());
        let n = grid.len();
        let in_bufs: Vec<_> = (0..n * NUM_IN_PORTS * VC_SLOTS)
            .map(|_| sim.fifo_with_capacity::<Packet>(INTERCONNECT_CREDIT_SLOTS))
            .collect();
        let credit: Vec<_> = (0..n * 4 * VC_SLOTS)
            .map(|_| sim.reg(INTERCONNECT_CREDIT_SLOTS as u32))
            .collect();
        let ext_credit: Vec<_> = (0..n * NUM_OUT_PORTS * VC_SLOTS)
            .map(|_| sim.reg(INTERCONNECT_CREDIT_SLOTS as u32))
            .collect();
        let inject: Vec<_> = (0..n * NUM_OUT_PORTS)
            .map(|_| sim.fifo::<Packet>())
            .collect();
        // Ingress: exactly one deeper than the credit window, so everything
        // the network may have in flight toward this node can always land
        // and the link input buffers never stall transit traffic. See
        // `params::INGRESS_FIFO_DEPTH`.
        let deliver: Vec<_> = (0..n * VC_SLOTS)
            .map(|_| sim.fifo_with_capacity::<Packet>(super::params::ingress_fifo_depth()))
            .collect();
        let mesh = Rc::new(Mesh {
            grid,
            in_bufs,
            credit,
            ext_credit,
            inject,
            deliver,
            tracer,
            topo: Some(topo),
            link: link.or_else(|| Some(Rc::new(IdealLink) as Rc<dyn LinkModel>)),
            cycle: Cell::new(0),
            transit: RefCell::new(Vec::new()),
            serdes: (0..n * 4).map(|_| RefCell::new(None)).collect(),
            location_to_group: RefCell::new(HashMap::new()),
        });
        sim.add_module(mesh.clone());
        mesh
    }

    pub fn node_index(&self, x: usize, y: usize) -> usize {
        self.grid
            .loc_to_idx(Location {
                x: x as u32,
                y: y as u32,
            })
            .expect("node_index: out of grid bounds")
    }

    /// This node's `NUM_VC` per-VC delivery buffers, one per logical port
    /// (see [`Self::deliver`]'s doc for why they're kept separate). Does not
    /// include the reserved control lane -- see [`Self::deliver_ctrl`].
    pub fn deliver_vcs(&self, node: usize) -> Vec<Rc<Fifo<Packet>>> {
        (0..NUM_VC)
            .map(|vc| self.deliver[self.deliver_idx(node, vc)].clone())
            .collect()
    }

    /// This node's reserved `Request`/`Response` delivery buffer -- see
    /// [`VC_SLOTS`] for why control traffic can't just use one of
    /// [`Self::deliver_vcs`]'s per-port lanes.
    pub fn deliver_ctrl(&self, node: usize) -> Rc<Fifo<Packet>> {
        self.deliver[self.deliver_idx(node, NUM_VC)].clone()
    }

    fn buf_idx(&self, node: usize, p: InPort, vc: usize) -> usize {
        (node * NUM_IN_PORTS + p.idx()) * VC_SLOTS + vc
    }
    fn credit_idx(&self, node: usize, d: Dir, vc: usize) -> usize {
        (node * 4 + d.idx()) * VC_SLOTS + vc
    }
    /// Index into [`Self::serdes`] -- no `vc` term, since the serializer is
    /// shared across every VC crossing this `(node, d)` hop.
    fn serdes_idx(&self, node: usize, d: Dir) -> usize {
        node * 4 + d.idx()
    }
    fn ext_credit_idx(&self, node: usize, out_idx: usize, vc: usize) -> usize {
        (node * NUM_OUT_PORTS + out_idx) * VC_SLOTS + vc
    }
    fn deliver_idx(&self, node: usize, vc: usize) -> usize {
        node * VC_SLOTS + vc
    }
    fn inject_idx(&self, node: usize, out_idx: usize) -> usize {
        node * NUM_OUT_PORTS + out_idx
    }

    /// Which of `node`'s [`NUM_OUT_PORTS`] injection lanes (see
    /// [`Self::inject`]) a locally-generated packet bound for `target`
    /// should enter -- `Self::route`'s classification, exposed so
    /// [`crate::fabric`]'s `Uplink` can pre-sort each ready outbox by
    /// out-port without needing to know `Dir`/`OutPort`'s internals.
    pub fn out_lane_index(&self, node: usize, target: Location) -> usize {
        let loc = self.grid.idx_to_loc(node);
        Self::route(loc, target).idx()
    }

    /// This node's injection lane for out-port index `out_idx` (see
    /// [`Self::out_lane_index`]).
    pub fn inject_lane(&self, node: usize, out_idx: usize) -> Rc<Fifo<Packet>> {
        self.inject[self.inject_idx(node, out_idx)].clone()
    }

    /// Convenience combining [`Self::out_lane_index`] + [`Self::inject_lane`]:
    /// the lane a locally-generated packet bound for `target` should be
    /// injected into at `node`.
    pub fn inject_toward(&self, node: usize, target: Location) -> Rc<Fifo<Packet>> {
        self.inject_lane(node, self.out_lane_index(node, target))
    }

    /// Register a group at a location, enabling deliver event recording to use
    /// the group ID when tracing packets delivered to this location.
    pub fn register_group(&self, loc: Location, group_id: u32) {
        self.location_to_group.borrow_mut().insert(loc, group_id);
    }

    /// Look up which group (if any) is at the given location.
    pub fn location_to_group(&self, loc: Location) -> Option<u32> {
        self.location_to_group.borrow().get(&loc).copied()
    }

    /// Get access to the mesh's grid for coordinate conversions.
    /// Report every packet still sitting in the mesh, and what its hop is
    /// waiting on. Used to tell a genuine routing/credit deadlock apart from a
    /// design that simply hasn't finished: after the design goes quiet, any
    /// packet still buffered here is stuck, and this says exactly where and
    /// why.
    pub fn dump_stuck(&self) -> String {
        use std::fmt::Write as _;
        let mut out = String::new();
        let mut total = 0usize;
        for node in 0..self.grid.len() {
            let loc = self.grid.idx_to_loc(node);
            for (pi, p) in IN_PORTS.iter().enumerate() {
                for vc in 0..VC_SLOTS {
                    let buf = &self.in_bufs[(node * NUM_IN_PORTS + pi) * VC_SLOTS + vc];
                    if buf.len() == 0 {
                        continue;
                    }
                    total += buf.len();
                    let pkts = buf.buffered();
                    let head = &pkts[0];
                    // Where does the head want to go next, and does it have credit?
                    let outp = Self::route(loc, head.target);
                    let (nxt, cred) = match outp {
                        OutPort::Deliver => (
                            "DELIVER".to_string(),
                            self.deliver[self.deliver_idx(node, vc)].not_full() as u32,
                        ),
                        OutPort::Dir(d) => {
                            let c = self.credit[self.credit_idx(node, d, vc)].read();
                            (format!("{:?}", d), c)
                        }
                    };
                    let _ = writeln!(
                        out,
                        "  node({},{}) in={:?} vc={} holds {:>3} pkt(s) | head->target({},{}) sid={} pid={} | next={} credit/space={}",
                        loc.x, loc.y, p, vc, buf.len(),
                        head.target.x, head.target.y,
                        head.msg.id.sid.id, head.msg.id.pid,
                        nxt, cred
                    );
                }
            }
            for vc in 0..VC_SLOTS {
                let d = &self.deliver[self.deliver_idx(node, vc)];
                if d.len() > 0 {
                    total += d.len();
                    let pkts = d.buffered();
                    let _ = writeln!(
                        out,
                        "  node({},{}) DELIVER-Q vc={} holds {:>3} pkt(s) | head sid={} pid={}  <- consumer (Demux) is not draining",
                        loc.x, loc.y, vc, d.len(),
                        pkts[0].msg.id.sid.id, pkts[0].msg.id.pid
                    );
                }
            }
        }
        format!("mesh holds {} undelivered packet(s)\n{}", total, out)
    }

    pub fn grid(&self) -> &Grid {
        &self.grid
    }

    /// True iff the hop from `node` toward its neighbor in direction `d`
    /// crosses a chip boundary (both spend and credit-return are exempt on
    /// such links, so no credit ever crosses a boundary). Always false for a
    /// single-chip mesh.
    fn crosses_boundary(&self, node: usize, d: Dir) -> bool {
        let Some(topo) = &self.topo else { return false };
        let loc = self.grid.idx_to_loc(node);
        let (dx, dy) = d.delta();
        let nx = (loc.x as i32 + dx) as u32;
        let ny = (loc.y as i32 + dy) as u32;
        topo.chip_of(loc) != topo.chip_of(Location { x: nx, y: ny })
    }

    /// Extra cycles a flit spends crossing the boundary at the hop from `node`
    /// in direction `d`. Callers must only invoke this once [`Self::crosses_boundary`]
    /// has confirmed the hop actually crosses a chip boundary -- an on-chip hop
    /// must never be charged a cross-chip link's latency.
    fn boundary_latency(&self, node: usize, d: Dir) -> u32 {
        match (&self.topo, &self.link) {
            (Some(topo), Some(link)) => {
                let loc = self.grid.idx_to_loc(node);
                let (dx, dy) = d.delta();
                let nloc = Location {
                    x: (loc.x as i32 + dx) as u32,
                    y: (loc.y as i32 + dy) as u32,
                };
                link.latency(topo.chip_of(loc), topo.chip_of(nloc))
            }
            _ => 0,
        }
    }

    /// Flits per cycle the boundary link at the hop from `node` in direction
    /// `d` can carry. Callers must only invoke this once [`Self::crosses_boundary`]
    /// has confirmed the hop actually crosses a chip boundary -- an on-chip
    /// hop must never be throttled by a cross-chip link's bandwidth.
    fn boundary_bandwidth(&self, node: usize, d: Dir) -> u32 {
        match (&self.topo, &self.link) {
            (Some(topo), Some(link)) => {
                let loc = self.grid.idx_to_loc(node);
                let (dx, dy) = d.delta();
                let nloc = Location {
                    x: (loc.x as i32 + dx) as u32,
                    y: (loc.y as i32 + dy) as u32,
                };
                link.bandwidth(topo.chip_of(loc), topo.chip_of(nloc))
            }
            _ => u32::MAX,
        }
    }

    /// `Some(beats)` iff the boundary hop from `node` in direction `d` needs
    /// SerDes beat-splitting at all -- i.e. [`LinkModel::link_width_bits`]
    /// returns `Some(w)` with `w < tile_bits()` -- where `beats` is
    /// `ceil(tile_bits()/w)`, the number of cycles one tile takes to fully
    /// cross. `None` for a link wide enough to carry a whole tile in one
    /// beat (including every existing [`IdealLink`]/[`UniformLink`], which
    /// never override `link_width_bits`) -- callers fall back to the
    /// ordinary whole-tile-per-cycle admission path in that case. Callers
    /// must only invoke this once [`Self::crosses_boundary`] has confirmed
    /// the hop actually crosses a chip boundary.
    fn boundary_serdes_beats(&self, node: usize, d: Dir) -> Option<u32> {
        let (topo, link) = (self.topo.as_ref()?, self.link.as_ref()?);
        let loc = self.grid.idx_to_loc(node);
        let (dx, dy) = d.delta();
        let nloc = Location {
            x: (loc.x as i32 + dx) as u32,
            y: (loc.y as i32 + dy) as u32,
        };
        let width = link.link_width_bits(topo.chip_of(loc), topo.chip_of(nloc))?;
        let bits = tile_bits();
        if width >= bits {
            return None; // wide enough to carry a whole tile in one beat
        }
        if width == 0 {
            return Some(u32::MAX); // zero-width link never finishes a beat -- permanent stall, mirroring bandwidth == 0's existing meaning
        }
        Some(bits.div_ceil(width))
    }

    /// Whether the boundary delay-line feeding `dst_buf` has room for one more
    /// in-flight flit. This is the credit-less link's *single* backpressure
    /// mechanism: a finite receive window ([`CROSS_CHIP_LINK_DEPTH`], the
    /// BSV `mkVCEdgeFifoLink` FIFO-depth analogue), so a stalled receiver
    /// can't grow `transit` without limit — and NOT a credit handshake (no
    /// credit is ever spent or returned across a boundary; see this module's
    /// backpressure audit). Kept keyed to [`CROSS_CHIP_LINK_DEPTH`] rather
    /// than [`INTERCONNECT_CREDIT_SLOTS`] so the boundary window is never
    /// silently conflated with the on-chip per-VC credit depth.
    fn transit_room(&self, dst_buf: usize) -> bool {
        let in_flight = self
            .transit
            .borrow()
            .iter()
            .filter(|t| t.dst_buf == dst_buf)
            .count();
        in_flight < CROSS_CHIP_LINK_DEPTH
    }

    /// True iff injection at `node` is exempt from ext-credit gating: node
    /// `(0,0)` (BSV's preemption-unit path, always) plus, in a multi-chip
    /// mesh, every chip corner (each chip's own scheduler control traffic).
    fn ext_exempt(&self, node: usize) -> bool {
        if node == 0 {
            return true;
        }
        if let Some(topo) = &self.topo {
            let loc = self.grid.idx_to_loc(node);
            return loc == topo.sched_corner_of(loc);
        }
        false
    }

    fn neighbor(&self, node: usize, d: Dir) -> usize {
        let loc = self.grid.idx_to_loc(node);
        let (dx, dy) = d.delta();
        let nx = loc.x as i32 + dx;
        let ny = loc.y as i32 + dy;
        self.grid
            .loc_to_idx(Location {
                x: nx as u32,
                y: ny as u32,
            })
            .expect("route only steps toward an in-bounds target")
    }

    fn route(loc: Location, target: Location) -> OutPort {
        if loc.x != target.x {
            OutPort::Dir(if target.x > loc.x {
                Dir::PlusX
            } else {
                Dir::MinusX
            })
        } else if loc.y != target.y {
            OutPort::Dir(if target.y > loc.y {
                Dir::PlusY
            } else {
                Dir::MinusY
            })
        } else {
            OutPort::Deliver
        }
    }

    /// `Request`/`Response` bodies always route to the reserved control lane
    /// ([`VC_SLOTS`], slot `NUM_VC`) -- their `id.pid`/`requester_pid` fields
    /// name a port on some *other* node (the target being resolved, or the
    /// requester waiting on an answer), not a queue that exists at this
    /// packet's own destination, so keying a data-lane VC off either would
    /// risk aliasing an unrelated data port that happens to share the same
    /// number. Everything else (`Data`/`ConfigFragment`/`Divider`/`Inner`) is
    /// addressed to `id.pid` as a real queue at its destination, so it keys
    /// the matching per-port data lane directly.
    fn vc_of(pkt: &Packet) -> usize {
        match &pkt.msg.body {
            // Control-plane traffic rides the reserved lane so it never aliases
            // a data port's VC. A `StreamTarget` header is metadata about some
            // *other* node's forward target (like a `Request`/`Response`'s
            // `id.pid`), not a real queue at its own destination, so it belongs
            // on the control lane too -- and this keeps it off the data VCs
            // whose in-order delivery it must not perturb.
            ChannelMessageBody::Request { .. }
            | ChannelMessageBody::Response { .. }
            | ChannelMessageBody::StreamTarget { .. } => NUM_VC,
            _ => (pkt.msg.id.pid as usize) % NUM_VC,
        }
    }

    /// `Tag_Terminate`/`Tag_Unblock`-equivalent: credit-free control traffic.
    /// `ChannelMessageBody::Divider` is the closest existing analogue; real
    /// cancel/terminate messages aren't modelled on this type yet.
    fn is_credit_free(pkt: &Packet) -> bool {
        matches!(pkt.msg.body, ChannelMessageBody::Divider)
    }

    /// Return a credit for freeing `in_bufs[node][inp][vc]`, to whichever
    /// neighbor (or the node's own ext-injection path) sent into it.
    fn credit_back(
        &self,
        node: usize,
        inp: InPort,
        vc: usize,
        cdelta: &mut [i32],
        ext_delta: &mut [i32],
    ) {
        match inp {
            InPort::Ext(_) => {
                // Deliberately nothing. The injection credit is end-to-end: it
                // is returned where the packet leaves the network (the
                // `OutPort::Deliver` arm in `eval`), mirroring BSV, where
                // `mkVCInputUnit::credit_reg` is only replenished by the
                // *destination* `mkVCOutputUnit`'s `do_ack`. Returning it here,
                // when the flit merely vacated its own injection buffer one hop
                // in, meant a stalled consumer never throttled its producer.
            }
            InPort::Dir(d) => {
                // Credit never crosses a chip boundary: freeing a buffer that
                // was filled by a cross-chip neighbor returns no credit.
                if self.crosses_boundary(node, d) {
                    return;
                }
                let sender = self.neighbor(node, d);
                cdelta[self.credit_idx(sender, d.opposite(), vc)] += 1;
            }
        }
    }
}

impl Module for Mesh {
    fn eval(&self) {
        if let Some(tracer) = &self.tracer {
            tracer.tick();
        }
        let n = self.grid.len();
        let mut cdelta = vec![0i32; self.credit.len()];
        let mut ext_delta = vec![0i32; self.ext_credit.len()];

        self.cycle.set(self.cycle.get() + 1);
        let now = self.cycle.get();

        // Phase 0: land any cross-chip flits whose boundary latency has now
        // elapsed into the receiver's input buffer. At most one flit per
        // destination buffer per cycle (a second enq would violate the FIFO's
        // one-write-per-cycle contract), and once a destination is passed over
        // this cycle (buffer full, or an earlier same-buffer flit still in
        // flight) every later flit for it is held back too, preserving per-link
        // FIFO order.
        if !self.transit.borrow().is_empty() {
            let pending = std::mem::take(&mut *self.transit.borrow_mut());
            let mut blocked: Vec<usize> = Vec::new();
            let mut kept: Vec<Transit> = Vec::with_capacity(pending.len());
            for t in pending {
                if t.ready <= now
                    && !blocked.contains(&t.dst_buf)
                    && self.in_bufs[t.dst_buf].not_full()
                {
                    self.in_bufs[t.dst_buf].enq(t.pkt);
                    blocked.push(t.dst_buf);
                    continue;
                }
                if !blocked.contains(&t.dst_buf) {
                    blocked.push(t.dst_buf);
                }
                kept.push(t);
            }
            *self.transit.borrow_mut() = kept;
        }

        // Phase 1: admit from each of this node's NUM_OUT_PORTS injection
        // lanes into the matching Ext(out_port) input buffer, gated by that
        // lane's own ext-credit (except node (0,0), and every chip corner in
        // a multi-chip mesh, BSV-exempt) -- one admission per lane per cycle,
        // so up to NUM_OUT_PORTS packets (one per distinct out-port) can
        // enter the mesh from a single node in the same cycle.
        for node in 0..n {
            let exempt = self.ext_exempt(node);
            for out_idx in 0..NUM_OUT_PORTS {
                let inj = &self.inject[self.inject_idx(node, out_idx)];
                if !inj.not_empty() {
                    continue;
                }
                let pkt = inj.first();
                let vc = Self::vc_of(&pkt);
                let credit_free = Self::is_credit_free(&pkt);
                let ci = self.ext_credit_idx(node, out_idx, vc);
                let has_credit = credit_free
                    || exempt
                    || (self.ext_credit[ci].read() as i32 + ext_delta[ci] > 0);
                let buf = &self.in_bufs[self.buf_idx(node, InPort::Ext(OUT_PORTS[out_idx]), vc)];
                if has_credit && buf.not_full() {
                    buf.enq(pkt);
                    inj.deq();
                    if !(credit_free || exempt) {
                        ext_delta[ci] -= 1;
                    }
                }
            }
        }

        // Phase 2: per node, per out_port, admit ready candidates (lowest
        // in_port then lowest VC wins contention on a given destination
        // buffer). Each VC's destination is its own dedicated buffer --
        // `deliver[node][vc]` for `Deliver` (see its doc), or the neighbor's
        // own `in_bufs[nb][dir.opposite()][vc]` for `Dir(d)` -- so at most
        // one admission per (out_port, vc) per cycle avoids double-enqueuing
        // that one buffer, while *different* VCs to the same out_port each
        // get their own independent shot (up to `LANES` distinct VCs per
        // cycle for `Dir`, matching the dual-lane link -- throttled further
        // to a boundary's own `bandwidth` when the hop crosses a chip
        // boundary; unbounded for `Deliver`, since unlike a shared link,
        // separate per-VC delivery buffers have no shared bandwidth to
        // ration).
        for node in 0..n {
            let loc = self.grid.idx_to_loc(node);
            for &out in &OUT_PORTS {
                let vc_cap = match out {
                    OutPort::Deliver => VC_SLOTS,
                    OutPort::Dir(d) => {
                        if self.crosses_boundary(node, d) {
                            (self.boundary_bandwidth(node, d).min(LANES as u32)) as usize
                        } else {
                            LANES
                        }
                    }
                };
                // Advance this hop's shared SerDes serializer (if a tile is
                // mid-serialization) by one beat before the admission scan
                // below runs, so a tile that finishes serializing this cycle
                // frees the slot in time for a new one to start the very
                // same cycle -- no idle gap between back-to-back tiles.
                if let OutPort::Dir(d) = out {
                    if self.crosses_boundary(node, d)
                        && self.boundary_serdes_beats(node, d).is_some()
                    {
                        let sidx = self.serdes_idx(node, d);
                        let mut slot = self.serdes[sidx].borrow_mut();
                        if let Some(state) = slot.as_mut() {
                            if state.beats_remaining > 1 {
                                state.beats_remaining -= 1;
                            } else if self.transit_room(state.dst_buf) {
                                let state = slot.take().unwrap();
                                self.transit.borrow_mut().push(Transit {
                                    ready: now + state.latency as u64,
                                    dst_buf: state.dst_buf,
                                    pkt: state.pkt,
                                });
                            }
                            // else: this was the last beat, but the receiver's
                            // transit window is full -- hold the completed
                            // tile (`beats_remaining` stays at 1) and retry
                            // the hand-off next cycle, mirroring how the
                            // ideal-hop path already stalls admission when
                            // its downstream buffer has no room.
                        }
                    }
                }
                let mut admitted_vc = [false; VC_SLOTS];
                let mut admitted_total = 0usize;
                for &inp in &IN_PORTS {
                    if admitted_total >= vc_cap {
                        break;
                    }
                    for vc in 0..VC_SLOTS {
                        if admitted_total >= vc_cap || admitted_vc[vc] {
                            continue;
                        }
                        let buf = &self.in_bufs[self.buf_idx(node, inp, vc)];
                        if !buf.not_empty() {
                            continue;
                        }
                        let mut pkt = buf.first();
                        if Self::route(loc, pkt.target) != out {
                            continue;
                        }
                        // Stamp the injecting port the first time the packet
                        // leaves its local injection lane, so the destination
                        // can return the credit to the port that spent it
                        // (BSV's `VCDataFlit.src_x/src_y` + `vc`).
                        if let InPort::Ext(src_out) = inp {
                            if pkt.src.is_none() {
                                pkt.src = Some((node, src_out.idx()));
                            }
                        }
                        let credit_free = Self::is_credit_free(&pkt);
                        let admitted_here = match out {
                            OutPort::Deliver => {
                                let didx = self.deliver_idx(node, vc);
                                if self.deliver[didx].not_full() {
                                    // End-to-end credit return: the injecting
                                    // port gets its credit back only now, when
                                    // the packet leaves the network at its
                                    // destination -- not when it vacated the
                                    // source's input buffer. This is what makes
                                    // a stalled consumer throttle the *source*
                                    // instead of letting the backlog pile up
                                    // inside the mesh (BSV returns it in
                                    // `mkVCOutputUnit`'s `do_ack`, on the
                                    // consumer's dequeue). Without it, sources
                                    // are never throttled, `deliver` fills, the
                                    // input buffers back up, and -- because
                                    // `vc = pid` -- a stalled flow head-of-line
                                    // blocks unrelated transit on the same VC.
                                    if !credit_free {
                                        if let Some((src_node, src_out)) = pkt.src {
                                            ext_delta
                                                [self.ext_credit_idx(src_node, src_out, vc)] += 1;
                                        }
                                    }
                                    if let Some(tracer) = &self.tracer {
                                        if let Some(&dst_group) = self.location_to_group.borrow().get(&loc) {
                                            let dst_port = pkt.msg.id.pid;
                                            tracer.record_deliver(dst_group, dst_port, &pkt.msg);
                                        } else {
                                            // Fallback to location-based recording if no group mapping exists
                                            tracer.record(loc, &pkt.msg);
                                        }
                                    }
                                    self.deliver[didx].enq(pkt);
                                    buf.deq();
                                    true
                                } else {
                                    false
                                }
                            }
                            OutPort::Dir(d) => {
                                let nb = self.neighbor(node, d);
                                let dst_buf = self.buf_idx(nb, InPort::Dir(d.opposite()), vc);
                                let cidx = self.credit_idx(node, d, vc);
                                // A chip-boundary link carries no credit: gate
                                // only on the downstream buffer's room, never
                                // spend a credit for the hop.
                                let crossing = self.crosses_boundary(node, d);
                                let serdes_beats = if crossing {
                                    self.boundary_serdes_beats(node, d)
                                } else {
                                    None
                                };
                                if let Some(beats_total) = serdes_beats {
                                    // Link narrower than a tile: admission
                                    // means "start serializing this tile onto
                                    // the shared serializer" (see
                                    // `SerdesState`), not "land it now or
                                    // queue it for the delay-line directly".
                                    // The serializer (advanced once per cycle
                                    // just above, before this scan runs)
                                    // hands the tile to the ordinary `Transit`
                                    // delay-line once fully serialized.
                                    let sidx = self.serdes_idx(node, d);
                                    if self.serdes[sidx].borrow().is_some() {
                                        false // busy with another VC's tile
                                    } else {
                                        let latency = self.boundary_latency(node, d);
                                        *self.serdes[sidx].borrow_mut() = Some(SerdesState {
                                            pkt,
                                            dst_buf,
                                            beats_remaining: beats_total,
                                            latency,
                                        });
                                        buf.deq();
                                        true
                                    }
                                } else {
                                    let has_credit = credit_free
                                        || crossing
                                        || (self.credit[cidx].read() as i32 + cdelta[cidx] > 0);
                                    let latency = if crossing {
                                        self.boundary_latency(node, d)
                                    } else {
                                        0
                                    };
                                    if latency > 0 {
                                        // Cross-chip link with latency: hand the
                                        // flit to the boundary delay-line (it
                                        // lands in `dst_buf` `latency` cycles
                                        // later, in Phase 0), gated by the finite
                                        // in-flight window. No credit crosses the
                                        // boundary.
                                        if self.transit_room(dst_buf) {
                                            self.transit.borrow_mut().push(Transit {
                                                ready: now + latency as u64,
                                                dst_buf,
                                                pkt,
                                            });
                                            buf.deq();
                                            true
                                        } else {
                                            false
                                        }
                                    } else if has_credit && self.in_bufs[dst_buf].not_full() {
                                        // Ideal / on-chip hop: land in the
                                        // neighbor buffer this cycle, exactly as
                                        // before.
                                        self.in_bufs[dst_buf].enq(pkt);
                                        buf.deq();
                                        if !credit_free && !crossing {
                                            cdelta[cidx] -= 1;
                                        }
                                        true
                                    } else {
                                        false
                                    }
                                }
                            }
                        };
                        if admitted_here {
                            admitted_vc[vc] = true;
                            admitted_total += 1;
                            // `credit_back` itself skips cross-chip input
                            // ports, so no credit is returned across a
                            // boundary.
                            if !credit_free {
                                self.credit_back(node, inp, vc, &mut cdelta, &mut ext_delta);
                            }
                        }
                    }
                }
            }
        }

        // Apply this cycle's credit deltas; visible starting next cycle
        // (Reg-staged), which is what gives credit return its 1-hop latency.
        for (i, r) in self.credit.iter().enumerate() {
            if cdelta[i] != 0 {
                let next = (r.read() as i32 + cdelta[i]).clamp(0, INTERCONNECT_CREDIT_SLOTS as i32);
                r.write(next as u32);
            }
        }
        for (i, r) in self.ext_credit.iter().enumerate() {
            if ext_delta[i] != 0 {
                let next =
                    (r.read() as i32 + ext_delta[i]).clamp(0, INTERCONNECT_CREDIT_SLOTS as i32);
                r.write(next as u32);
            }
        }
    }

    fn name(&self) -> &str {
        "Mesh"
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::elasticy::types::{ComputeType, Data, GlobalPortID, StreamID, Tile};
    use bsv_runtime::{Commit, Simulation};

    fn pkt_on_port(val: i64, target: Location, pid: u32) -> Packet {
        Packet {
            msg: ChannelMessage::data(
                Data::Tile(Tile::from_scalar(val)),
                0,
                1,
                0,
                GlobalPortID {
                    sid: StreamID {
                        id: 0,
                        compute_type: ComputeType::CU,
                    },
                    pid,
                },
            ),
            target,
            src: None,
        }
    }
    fn pkt(val: i64, target: Location) -> Packet {
        pkt_on_port(val, target, 0)
    }

    #[test]
    fn xy_route_delivers_to_target() {
        let mut sim = Simulation::new();
        let mesh = Mesh::build(&mut sim, 3, 3);
        let src = mesh.node_index(0, 0);
        let dst_loc = Location { x: 2, y: 2 };
        let dst = mesh.node_index(2, 2);

        let lane = mesh.inject_toward(src, dst_loc);
        lane.enq(pkt(7, dst_loc));
        lane.commit();

        let m = mesh.clone();
        let dst_deliver = m.deliver_vcs(dst)[0].clone();
        let ok = sim.run_until(50, || dst_deliver.not_empty());
        assert!(ok, "packet should be delivered");
        assert_eq!(dst_deliver.first().target, dst_loc);
    }

    #[test]
    fn build_with_tracer_records_the_same_delivery_a_plain_build_would_make() {
        let mut sim = Simulation::new();
        let tracer = crate::compiler::elasticy::trace::Tracer::new();
        let mesh = Mesh::build_with_tracer(&mut sim, 3, 3, Some(tracer.clone()));
        let src = mesh.node_index(0, 0);
        let dst_loc = Location { x: 2, y: 2 };
        let dst = mesh.node_index(2, 2);

        let lane = mesh.inject_toward(src, dst_loc);
        lane.enq(pkt(7, dst_loc));
        lane.commit();

        let m = mesh.clone();
        let dst_deliver = m.deliver_vcs(dst)[0].clone();
        let ok = sim.run_until(50, || dst_deliver.not_empty());
        assert!(
            ok,
            "packet should still be delivered with a tracer attached"
        );
        assert_eq!(dst_deliver.first().target, dst_loc);

        let events = tracer.events();
        assert_eq!(
            events.len(),
            1,
            "exactly one delivery should have been recorded"
        );
        assert_eq!(events[0].to, dst_loc);
        assert_eq!(events[0].cycle, sim.cycle());
    }

    #[test]
    fn two_packets_reach_distinct_targets() {
        let mut sim = Simulation::new();
        let mesh = Mesh::build(&mut sim, 4, 4);
        let a_dst = Location { x: 3, y: 0 };
        let b_dst = Location { x: 0, y: 3 };
        let lane_a = mesh.inject_toward(mesh.node_index(0, 0), a_dst);
        lane_a.enq(pkt(1, a_dst));
        lane_a.commit();
        let lane_b = mesh.inject_toward(mesh.node_index(3, 3), b_dst);
        lane_b.enq(pkt(2, b_dst));
        lane_b.commit();

        let m = mesh.clone();
        let da = m.node_index(3, 0);
        let db = m.node_index(0, 3);
        let da_deliver = m.deliver_vcs(da)[0].clone();
        let db_deliver = m.deliver_vcs(db)[0].clone();
        let ok = sim.run_until(80, || da_deliver.not_empty() && db_deliver.not_empty());
        assert!(ok, "both packets delivered");
    }

    #[test]
    fn credit_decrements_on_send_and_returns_only_after_a_cycle() {
        let mut sim = Simulation::new();
        let mesh = Mesh::build(&mut sim, 2, 1);
        let src = mesh.node_index(0, 0);
        let dst = mesh.node_index(1, 0);
        let dst_loc = Location { x: 1, y: 0 };

        let credit_idx = mesh.credit_idx(src, Dir::PlusX, 0);
        let before = mesh.credit[credit_idx].read();
        assert_eq!(before, INTERCONNECT_CREDIT_SLOTS as u32);

        let lane = mesh.inject_toward(src, dst_loc);
        lane.enq(pkt(1, dst_loc));
        lane.commit();

        // Cycle 1: admitted into src's Ext buffer (no PlusX send yet).
        sim.tick();
        assert_eq!(
            mesh.credit[credit_idx].read(),
            before,
            "no PlusX send has happened yet"
        );

        // Cycle 2: forwarded PlusX into dst's buffer — credit decremented,
        // visible starting next cycle.
        sim.tick();
        assert_eq!(
            mesh.credit[credit_idx].read(),
            before - 1,
            "credit consumed by the send"
        );

        // The flit is now sitting in dst's input buffer, not yet delivered —
        // it arrived this cycle, so the earliest dst's own eval() can act on
        // it (deliver it, freeing the buffer) is the *next* cycle. This is
        // exactly why credit can't return in fewer than one cycle after the
        // send that consumed it: dst cannot observe and free what was staged
        // into its buffer until the cycle after it commits.
        let dst_buf_len_before = mesh.in_bufs[mesh.buf_idx(dst, InPort::Dir(Dir::MinusX), 0)].len();
        assert_eq!(
            dst_buf_len_before, 1,
            "the flit is sitting in dst's input buffer"
        );
        assert_eq!(
            mesh.credit[credit_idx].read(),
            before - 1,
            "credit still unavailable while dst hasn't freed it"
        );

        // dst's next eval() delivers it (dst == target) and stages the
        // credit return; that same tick's commit already latches it.
        sim.tick();
        assert_eq!(
            mesh.credit[credit_idx].read(),
            before,
            "credit returned once dst actually freed the slot"
        );
    }

    #[test]
    fn distinct_vcs_advance_in_the_same_cycle_dual_lane() {
        let mut sim = Simulation::new();
        let mesh = Mesh::build(&mut sim, 2, 1);
        let src = mesh.node_index(0, 0);
        let dst = mesh.node_index(1, 0);
        let dst_loc = Location { x: 1, y: 0 };

        // Place two same-destination packets directly into src's Ext(PlusX)
        // buffer on two different VCs, committed together — isolating the
        // mesh-link dual-lane behaviour from injection's one-per-cycle
        // admission (a separate, single-flit, BSV `InputUnit` concern).
        let ext0 =
            mesh.in_bufs[mesh.buf_idx(src, InPort::Ext(OutPort::Dir(Dir::PlusX)), 0)].clone();
        let ext1 =
            mesh.in_bufs[mesh.buf_idx(src, InPort::Ext(OutPort::Dir(Dir::PlusX)), 1)].clone();
        ext0.enq(pkt_on_port(1, dst_loc, 0));
        ext0.commit();
        ext1.enq(pkt_on_port(2, dst_loc, 1));
        ext1.commit();

        sim.tick(); // both forwarded PlusX into dst's input buffers this cycle
        let got0 = mesh.in_bufs[mesh.buf_idx(dst, InPort::Dir(Dir::MinusX), 0)].len();
        let got1 = mesh.in_bufs[mesh.buf_idx(dst, InPort::Dir(Dir::MinusX), 1)].len();
        assert_eq!(
            (got0, got1),
            (1, 1),
            "both VCs advanced PlusX in the same cycle (dual lane)"
        );
    }

    #[test]
    fn self_targeted_and_remote_packets_inject_in_the_same_cycle() {
        // Regression test: before the per-out-port injection-lane split, a
        // node's local injection was a single shared Fifo servicing at most
        // one packet per cycle regardless of destination -- a self-loop
        // token (targeting this node's own Deliver) and a data packet
        // (targeting a neighbor via Dir), even on the SAME vc, would compete
        // for that one slot despite wanting completely independent
        // out-ports, and a persistently-ready self-loop could starve the
        // data packet indefinitely (the deadlock mechanism this fix
        // addresses). Confirms both now admit from the same node in the
        // same cycle.
        let mut sim = Simulation::new();
        let mesh = Mesh::build(&mut sim, 2, 1);
        let src = mesh.node_index(0, 0);
        let self_loc = Location { x: 0, y: 0 };
        let remote_loc = Location { x: 1, y: 0 };

        // Different targets from the same node land in different lanes.
        assert_ne!(
            mesh.out_lane_index(src, self_loc),
            mesh.out_lane_index(src, remote_loc)
        );

        let self_lane = mesh.inject_toward(src, self_loc);
        let remote_lane = mesh.inject_toward(src, remote_loc);
        // Same pid (and so the same vc) on purpose -- the fix must not rely
        // on vc separation, only on the out-port split.
        self_lane.enq(pkt(1, self_loc));
        self_lane.commit();
        remote_lane.enq(pkt(2, remote_loc));
        remote_lane.commit();

        sim.tick(); // one Mesh::eval() call: Phase 1 should admit BOTH lanes

        let self_admitted =
            mesh.in_bufs[mesh.buf_idx(src, InPort::Ext(OutPort::Deliver), 0)].not_empty();
        let remote_admitted =
            mesh.in_bufs[mesh.buf_idx(src, InPort::Ext(OutPort::Dir(Dir::PlusX)), 0)].not_empty();
        assert!(
            self_admitted && remote_admitted,
            "both distinct-out-port packets admitted in the same cycle"
        );
    }

    #[test]
    fn divider_messages_bypass_credit_accounting() {
        let mut sim = Simulation::new();
        let mesh = Mesh::build(&mut sim, 2, 1);
        let src = mesh.node_index(0, 0);
        let dst_loc = Location { x: 1, y: 0 };
        let credit_idx = mesh.credit_idx(src, Dir::PlusX, 0);
        let before = mesh.credit[credit_idx].read();

        let mut divider = pkt(1, dst_loc);
        divider.msg.body = ChannelMessageBody::Divider;
        let lane = mesh.inject_toward(src, dst_loc);
        lane.enq(divider);
        lane.commit();
        sim.run(3);

        assert_eq!(
            mesh.credit[credit_idx].read(),
            before,
            "credit-free traffic never touches the counter"
        );
    }

    #[test]
    fn node_zero_injection_is_exempt_from_ext_credit_gating() {
        let mut sim = Simulation::new();
        let mesh = Mesh::build(&mut sim, 2, 2);
        let node0 = mesh.node_index(0, 0);

        let dst_loc = Location { x: 1, y: 0 };

        // Drain node 0's ext-credit (for the lane this packet will use) to
        // zero by hand (bypassing the normal refill path) to prove injection
        // there proceeds regardless.
        let out_idx = mesh.out_lane_index(node0, dst_loc);
        let ci = mesh.ext_credit_idx(node0, out_idx, 0);
        mesh.ext_credit[ci].write(0);

        let lane = mesh.inject_toward(node0, dst_loc);
        lane.enq(pkt(1, dst_loc));
        lane.commit();

        let dst = mesh.node_index(1, 0);
        let m = mesh.clone();
        let dst_deliver = m.deliver_vcs(dst)[0].clone();
        let ok = sim.run_until(20, || dst_deliver.not_empty());
        assert!(
            ok,
            "node (0,0)'s injection should succeed even with zero ext-credit"
        );
    }

    #[test]
    fn cross_chip_hop_consumes_no_credit_at_the_boundary() {
        use crate::compiler::elasticy::topology::ChipTopology;
        let mut sim = Simulation::new();
        let topo = ChipTopology::default(); // 14x16, chip0 x[0,6], chip1 x[7,13]
        let mesh = Mesh::build_multichip(&mut sim, topo, None, None);

        let src = mesh.node_index(3, 3); // chip 0 interior
        let dst_loc = Location { x: 10, y: 3 }; // chip 1 interior
        let dst = mesh.node_index(10, 3);

        // The boundary link is the PlusX hop x=6 -> x=7.
        let bnode = mesh.node_index(6, 3);
        let bidx = mesh.credit_idx(bnode, Dir::PlusX, 0);
        let before = mesh.credit[bidx].read();
        assert_eq!(before, INTERCONNECT_CREDIT_SLOTS as u32);

        let lane = mesh.inject_toward(src, dst_loc);
        lane.enq(pkt(7, dst_loc));
        lane.commit();

        let m = mesh.clone();
        let dst_deliver = m.deliver_vcs(dst)[0].clone();
        let ok = sim.run_until(80, || dst_deliver.not_empty());
        assert!(ok, "cross-chip packet delivered");
        assert_eq!(dst_deliver.first().target, dst_loc);
        assert_eq!(
            mesh.credit[bidx].read(),
            before,
            "no credit is ever spent (or returned) across a chip boundary"
        );
    }

    #[test]
    fn multi_hop_transit_is_credit_exempt_on_both_crossed_boundaries() {
        use crate::compiler::elasticy::topology::ChipTopology;
        let mut sim = Simulation::new();
        let topo = ChipTopology::default();
        let mesh = Mesh::build_multichip(&mut sim, topo, None, None);

        let src = mesh.node_index(3, 3); // chip 0
        let dst_loc = Location { x: 10, y: 10 }; // chip 3 (BR)
        let dst = mesh.node_index(10, 10);

        // XY route crosses chip0->chip1 at (6,3)->(7,3), then chip1->chip3 at
        // (10,7)->(10,8).
        let bx = mesh.credit_idx(mesh.node_index(6, 3), Dir::PlusX, 0);
        let by = mesh.credit_idx(mesh.node_index(10, 7), Dir::PlusY, 0);
        let bx0 = mesh.credit[bx].read();
        let by0 = mesh.credit[by].read();

        let lane = mesh.inject_toward(src, dst_loc);
        lane.enq(pkt(9, dst_loc));
        lane.commit();

        let m = mesh.clone();
        let dst_deliver = m.deliver_vcs(dst)[0].clone();
        let ok = sim.run_until(120, || dst_deliver.not_empty());
        assert!(ok, "packet routed across two chip boundaries is delivered");
        assert_eq!(
            mesh.credit[bx].read(),
            bx0,
            "first boundary stays credit-less"
        );
        assert_eq!(
            mesh.credit[by].read(),
            by0,
            "second boundary stays credit-less"
        );
    }

    #[test]
    fn boundary_latency_delays_a_cross_chip_flit_but_still_delivers_it() {
        use crate::compiler::elasticy::topology::ChipTopology;
        // Same single-boundary route as the credit test, once with an ideal
        // link and once with a latency-8 link: the latency run must deliver the
        // *same* packet, just strictly later.
        let deliver_cycle = |latency: u32| -> (u64, Location) {
            let mut sim = Simulation::new();
            let topo = ChipTopology::default();
            let link: Option<Rc<dyn LinkModel>> = if latency == 0 {
                None
            } else {
                Some(Rc::new(UniformLink::with_latency(latency)))
            };
            let mesh = Mesh::build_multichip(&mut sim, topo, link, None);
            let src = mesh.node_index(3, 3);
            let dst_loc = Location { x: 10, y: 3 };
            let dst = mesh.node_index(10, 3);
            let lane = mesh.inject_toward(src, dst_loc);
            lane.enq(pkt(7, dst_loc));
            lane.commit();
            let m = mesh.clone();
            let dst_deliver = m.deliver_vcs(dst)[0].clone();
            let ok = sim.run_until(200, || dst_deliver.not_empty());
            assert!(ok, "cross-chip packet delivered (latency={latency})");
            (sim.cycle() as u64, dst_deliver.first().target)
        };

        let (ideal_cycle, ideal_target) = deliver_cycle(0);
        let (slow_cycle, slow_target) = deliver_cycle(8);
        assert_eq!(
            ideal_target, slow_target,
            "same packet delivered regardless of link latency"
        );
        assert!(
            slow_cycle >= ideal_cycle + 8,
            "an 8-cycle boundary link delays delivery by at least its latency (ideal={ideal_cycle}, slow={slow_cycle})"
        );
    }

    #[test]
    fn boundary_bandwidth_throttles_the_cross_chip_link() {
        use crate::compiler::elasticy::topology::ChipTopology;
        // A bandwidth-1 boundary link admits at most one flit per cycle across
        // the boundary, even though the fabric is otherwise dual-lane. Feed two
        // VCs at the boundary node and confirm only one crosses per cycle.
        let mut sim = Simulation::new();
        let topo = ChipTopology::default();
        let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(UniformLink {
            latency: 0,
            bandwidth: 1,
        }));
        let mesh = Mesh::build_multichip(&mut sim, topo, link, None);

        // Boundary hop is x=6 -> x=7 (chip0 -> chip1). Seed two VCs directly in
        // the boundary node's Ext(PlusX) buffers, both headed deeper into
        // chip1 (so they keep marching east through MinusX buffers rather
        // than ejecting).
        let bnode = mesh.node_index(6, 3);
        let dst_loc = Location { x: 9, y: 3 };
        let ext0 =
            mesh.in_bufs[mesh.buf_idx(bnode, InPort::Ext(OutPort::Dir(Dir::PlusX)), 0)].clone();
        let ext1 =
            mesh.in_bufs[mesh.buf_idx(bnode, InPort::Ext(OutPort::Dir(Dir::PlusX)), 1)].clone();
        ext0.enq(pkt_on_port(1, dst_loc, 0));
        ext0.commit();
        ext1.enq(pkt_on_port(2, dst_loc, 1));
        ext1.commit();

        // Total flits that have crossed the boundary = everything now sitting
        // in chip1's westmost MinusX buffers (any VC, any of the first two
        // interior columns they could have advanced to).
        let crossed = |m: &Mesh| -> usize {
            let mut c = 0;
            for x in [7usize, 8, 9] {
                for vc in 0..2 {
                    c += m.in_bufs[m.buf_idx(m.node_index(x, 3), InPort::Dir(Dir::MinusX), vc)]
                        .len();
                }
            }
            c
        };

        sim.tick(); // bandwidth 1 => only one VC crosses this cycle
        assert_eq!(
            crossed(&mesh),
            1,
            "a bandwidth-1 boundary link crosses exactly one flit per cycle"
        );
        sim.tick(); // the second VC crosses now
        assert_eq!(
            crossed(&mesh),
            2,
            "the second flit crosses on the following cycle"
        );
    }

    #[test]
    fn on_chip_hop_in_a_multichip_mesh_still_uses_credit() {
        use crate::compiler::elasticy::topology::ChipTopology;
        let mut sim = Simulation::new();
        let topo = ChipTopology::default();
        let mesh = Mesh::build_multichip(&mut sim, topo, None, None);

        // A purely on-chip PlusX hop within chip 0 (x=2 -> x=3) must still
        // spend a credit, exactly like the single-chip fabric.
        let hop = mesh.node_index(2, 3);
        let cidx = mesh.credit_idx(hop, Dir::PlusX, 0);
        let before = mesh.credit[cidx].read();

        let src = mesh.node_index(2, 3);
        let dst_loc = Location { x: 5, y: 3 };
        // Prevent immediate credit return by never delivering: still, the
        // send transiently decrements. Observe right after the send cycle.
        let lane = mesh.inject_toward(src, dst_loc);
        lane.enq(pkt(1, dst_loc));
        lane.commit();
        sim.tick(); // admit into Ext
        sim.tick(); // forward PlusX (2->3): credit decremented, visible next cycle
        assert_eq!(
            mesh.credit[cidx].read(),
            before - 1,
            "an on-chip hop consumes a credit even in a multichip mesh"
        );
    }

    #[test]
    fn on_chip_hop_bandwidth_is_not_throttled_by_a_slow_boundary_link() {
        use crate::compiler::elasticy::topology::ChipTopology;
        // Regression test: `boundary_bandwidth`'s underlying `LinkModel` call
        // doesn't know it's only meant to be consulted for a hop that actually
        // crosses a chip boundary -- `Mesh::eval`'s Phase 2 must gate the call
        // on `crosses_boundary` itself, or a bandwidth-1 boundary link would
        // spuriously throttle every purely-interior hop in the whole mesh too.
        let mut sim = Simulation::new();
        let topo = ChipTopology::default();
        let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(UniformLink {
            latency: 0,
            bandwidth: 1,
        }));
        let mesh = Mesh::build_multichip(&mut sim, topo, link, None);

        // A purely on-chip PlusX hop (x=2 -> x=3, both inside chip 0) fed two
        // VCs at once: the dual lane must still advance both in one cycle.
        let src = mesh.node_index(2, 3);
        let dst_loc = Location { x: 3, y: 3 };
        let ext0 =
            mesh.in_bufs[mesh.buf_idx(src, InPort::Ext(OutPort::Dir(Dir::PlusX)), 0)].clone();
        let ext1 =
            mesh.in_bufs[mesh.buf_idx(src, InPort::Ext(OutPort::Dir(Dir::PlusX)), 1)].clone();
        ext0.enq(pkt_on_port(1, dst_loc, 0));
        ext0.commit();
        ext1.enq(pkt_on_port(2, dst_loc, 1));
        ext1.commit();

        let dst = mesh.node_index(3, 3);
        let m = mesh.clone();
        let dst_deliver = m.deliver_vcs(dst)[0].clone();
        let ok = sim.run_until(20, || dst_deliver.not_empty());
        assert!(ok, "packet delivered");
        let got0 = mesh.in_bufs[mesh.buf_idx(dst, InPort::Dir(Dir::MinusX), 0)].len()
            + mesh.deliver_vcs(dst)[0].len();
        let got1 = mesh.in_bufs[mesh.buf_idx(dst, InPort::Dir(Dir::MinusX), 1)].len()
            + mesh.deliver_vcs(dst)[1].len();
        assert!(
            got0 > 0 && got1 > 0,
            "an on-chip dual-lane hop is unaffected by the boundary link's bandwidth cap"
        );
    }

    #[test]
    fn serdes_splits_a_tile_into_beats_and_reassembles_it_correctly() {
        use crate::compiler::elasticy::topology::ChipTopology;
        // Same single-boundary route as the other boundary tests, once over
        // an ideal link and once over a `NarrowLink` a quarter of a tile's
        // width (`tile_bits() == 64` today, so `width_bits: 16` => 4 beats).
        let deliver_cycle = |link: Option<Rc<dyn LinkModel>>| -> (u64, Location, i64) {
            let mut sim = Simulation::new();
            let topo = ChipTopology::default();
            let mesh = Mesh::build_multichip(&mut sim, topo, link, None);
            let src = mesh.node_index(3, 3);
            let dst_loc = Location { x: 10, y: 3 };
            let dst = mesh.node_index(10, 3);
            let lane = mesh.inject_toward(src, dst_loc);
            lane.enq(pkt(7, dst_loc));
            lane.commit();
            let m = mesh.clone();
            let dst_deliver = m.deliver_vcs(dst)[0].clone();
            let ok = sim.run_until(200, || dst_deliver.not_empty());
            assert!(ok, "cross-chip packet delivered");
            let delivered = dst_deliver.first();
            let val = match &delivered.msg.body {
                ChannelMessageBody::Data((crate::compiler::elasticy::types::Data::Tile(t), ..)) => t.vals[0],
                other => panic!("expected a Data(Tile) body, got {other:?}"),
            };
            (sim.cycle(), delivered.target, val)
        };

        let (ideal_cycle, ideal_target, ideal_val) = deliver_cycle(None);
        let narrow: Option<Rc<dyn LinkModel>> = Some(Rc::new(NarrowLink {
            width_bits: 16,
            latency: 0,
        }));
        let (narrow_cycle, narrow_target, narrow_val) = deliver_cycle(narrow);

        assert_eq!(
            narrow_target, ideal_target,
            "serialization must not corrupt the packet's target"
        );
        assert_eq!(
            narrow_val, ideal_val,
            "serialization must not corrupt the packet's payload"
        );
        assert!(
            narrow_cycle >= ideal_cycle + 3,
            "4 beats (64-bit tile over a 16-bit link) should take at least 3 cycles longer than 1 beat \
             (ideal={ideal_cycle}, narrow={narrow_cycle})"
        );
    }

    #[test]
    fn serdes_streams_back_to_back_tiles_with_no_idle_gap() {
        use crate::compiler::elasticy::topology::ChipTopology;
        let mut sim = Simulation::new();
        let topo = ChipTopology::default();
        let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(NarrowLink {
            width_bits: 16,
            latency: 0,
        }));
        let mesh = Mesh::build_multichip(&mut sim, topo, link, None);

        // Two packets on distinct VCs, both ready at the boundary node from
        // cycle 1, both headed further east so they keep advancing through
        // chip1 rather than ejecting (isolating the boundary serializer's
        // own pacing from delivery-side contention).
        let bnode = mesh.node_index(6, 3);
        let dst_loc = Location { x: 9, y: 3 };
        let lane0 =
            mesh.in_bufs[mesh.buf_idx(bnode, InPort::Ext(OutPort::Dir(Dir::PlusX)), 0)].clone();
        let lane1 =
            mesh.in_bufs[mesh.buf_idx(bnode, InPort::Ext(OutPort::Dir(Dir::PlusX)), 1)].clone();
        lane0.enq(pkt_on_port(1, dst_loc, 0));
        lane0.commit();
        lane1.enq(pkt_on_port(2, dst_loc, 1));
        lane1.commit();

        let crossed_at = |m: &Mesh, vc: usize| -> bool {
            [7usize, 8, 9].iter().any(|&x| {
                m.in_bufs[m.buf_idx(m.node_index(x, 3), InPort::Dir(Dir::MinusX), vc)].not_empty()
            })
        };
        let m = mesh.clone();
        let first_cycle = {
            let ok = sim.run_until(50, || crossed_at(&m, 0));
            assert!(ok, "first tile (4 beats) should cross the boundary");
            sim.cycle()
        };
        let second_cycle = {
            let ok = sim.run_until(50, || crossed_at(&m, 1));
            assert!(
                ok,
                "second tile should cross once the shared serializer frees up"
            );
            sim.cycle()
        };
        assert_eq!(
            second_cycle - first_cycle,
            4,
            "the second tile's 4 beats should start immediately after the first's last beat, \
             with no idle cycle on the shared serializer in between (first={first_cycle}, second={second_cycle})"
        );
    }

    #[test]
    fn serdes_latency_pipelines_with_the_serializer_not_serially_after_it() {
        use crate::compiler::elasticy::topology::ChipTopology;
        // width_bits: 8 => 8 beats/tile; latency: 10 => 10 extra cycles of
        // propagation delay after the *last* beat. If latency were (wrongly)
        // applied serially -- i.e. the serializer waited for tile 1's full
        // latency countdown before even starting tile 2 -- the two tiles'
        // arrivals would be `beats_total + latency` (18) cycles apart. Since
        // each tile's completed-serialization hand-off pushes to the
        // independent `Transit` delay-line and immediately frees the
        // serializer (see the beat-advance step in `Mesh::eval`), tile 2's
        // beats start streaming while tile 1's latency countdown is still
        // running in the background -- so the real gap should be exactly
        // `beats_total` (8), matching the serializer's own pipelined pacing.
        let mut sim = Simulation::new();
        let topo = ChipTopology::default();
        let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(NarrowLink {
            width_bits: 8,
            latency: 10,
        }));
        let mesh = Mesh::build_multichip(&mut sim, topo, link, None);

        let bnode = mesh.node_index(6, 3);
        let dst_loc = Location { x: 10, y: 3 };
        let dst = mesh.node_index(10, 3);
        let ext0 =
            mesh.in_bufs[mesh.buf_idx(bnode, InPort::Ext(OutPort::Dir(Dir::PlusX)), 0)].clone();
        let ext1 =
            mesh.in_bufs[mesh.buf_idx(bnode, InPort::Ext(OutPort::Dir(Dir::PlusX)), 1)].clone();
        ext0.enq(pkt_on_port(1, dst_loc, 0));
        ext0.commit();
        ext1.enq(pkt_on_port(2, dst_loc, 1));
        ext1.commit();

        let m = mesh.clone();
        let deliver0 = m.deliver_vcs(dst)[0].clone();
        let deliver1 = m.deliver_vcs(dst)[1].clone();

        let ok0 = sim.run_until(200, || deliver0.not_empty());
        assert!(ok0, "first tile should arrive");
        let cycle0 = sim.cycle();

        let ok1 = sim.run_until(200, || deliver1.not_empty());
        assert!(ok1, "second tile should arrive");
        let cycle1 = sim.cycle();

        assert_eq!(
            cycle1 - cycle0,
            8,
            "the second tile's arrival should trail the first's by exactly \
             beats_total (8) cycles, not beats_total + latency (18) -- each \
             tile's latency countdown must run independently of the shared \
             serializer's own pacing, not serially after it (got a gap of {})",
            cycle1 - cycle0
        );
    }

    #[test]
    fn serdes_shares_one_serializer_across_vcs() {
        use crate::compiler::elasticy::topology::ChipTopology;
        let mut sim = Simulation::new();
        let topo = ChipTopology::default();
        let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(NarrowLink {
            width_bits: 16,
            latency: 0,
        }));
        let mesh = Mesh::build_multichip(&mut sim, topo, link, None);

        let bnode = mesh.node_index(6, 3);
        let dst_loc = Location { x: 9, y: 3 };
        let lane0 =
            mesh.in_bufs[mesh.buf_idx(bnode, InPort::Ext(OutPort::Dir(Dir::PlusX)), 0)].clone();
        let lane1 =
            mesh.in_bufs[mesh.buf_idx(bnode, InPort::Ext(OutPort::Dir(Dir::PlusX)), 1)].clone();
        lane0.enq(pkt_on_port(1, dst_loc, 0));
        lane0.commit();
        lane1.enq(pkt_on_port(2, dst_loc, 1));
        lane1.commit();

        // Halfway through the first tile's 4 beats, the second tile's source
        // buffer must still be full -- it hasn't been dequeued, because the
        // one shared serializer for this boundary hop is still busy with the
        // first tile, not interleaving the two.
        sim.run(2);
        assert!(
            lane1.not_empty(),
            "second tile must still be waiting: the shared serializer is busy with the first"
        );
    }

    #[test]
    fn serdes_aggregate_throughput_across_contending_vcs_matches_one_shared_serializer() {
        use crate::compiler::elasticy::topology::ChipTopology;
        // Queue several tiles on each of two VCs at the same boundary hop --
        // if the two VCs wrongly got independent parallel serializers, the
        // combined crossing rate would be ~2/beats_per_tile; sharing one
        // serializer correctly caps it at exactly 1/beats_per_tile no matter
        // how many VCs have work queued up.
        let mut sim = Simulation::new();
        let topo = ChipTopology::default();
        let width_bits = 8u32;
        let beats_per_tile = 8u64; // tile_bits() (64) / width_bits
        let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(NarrowLink {
            width_bits,
            latency: 0,
        }));
        let mesh = Mesh::build_multichip(&mut sim, topo, link, None);

        let bnode = mesh.node_index(6, 3);
        let dst_loc = Location { x: 10, y: 3 }; // an actual delivery target, not just "keep marching"
        let dst = mesh.node_index(10, 3);
        let lane0 =
            mesh.in_bufs[mesh.buf_idx(bnode, InPort::Ext(OutPort::Dir(Dir::PlusX)), 0)].clone();
        let lane1 =
            mesh.in_bufs[mesh.buf_idx(bnode, InPort::Ext(OutPort::Dir(Dir::PlusX)), 1)].clone();

        // Pre-load 4 tiles on each VC directly into their (depth-14) input
        // buffers -- each enq()+commit() pair is a complete, independent
        // stage-then-apply on that one Fifo, so repeating it (without an
        // intervening `sim.tick()`, which would run the rest of the mesh
        // too) just keeps appending to the same queue.
        let n_tiles_per_vc = 4u64;
        for i in 0..n_tiles_per_vc {
            lane0.enq(pkt_on_port(i as i64, dst_loc, 0));
            lane0.commit();
            lane1.enq(pkt_on_port(100 + i as i64, dst_loc, 1));
            lane1.commit();
        }

        // The destination's `deliver_vcs` buffers default to depth 2 (no
        // program-level consumer is wired up at this raw-`Mesh` level) --
        // drain them every cycle exactly like a real always-ready consumer
        // would, into our own running count, rather than letting them fill
        // and backpressure the mesh after only 2 tiles per VC.
        let deliver0 = mesh.deliver_vcs(dst)[0].clone();
        let deliver1 = mesh.deliver_vcs(dst)[1].clone();
        let total_tiles = n_tiles_per_vc * 2;
        let mut received = 0u64;
        for _ in 0..500 {
            sim.tick();
            if deliver0.not_empty() {
                deliver0.deq();
                deliver0.commit();
                received += 1;
            }
            if deliver1.not_empty() {
                deliver1.deq();
                deliver1.commit();
                received += 1;
            }
            if received >= total_tiles {
                break;
            }
        }
        assert!(
            received >= total_tiles,
            "all {total_tiles} queued tiles across both VCs should eventually be delivered; got {received}"
        );

        let cycles = sim.cycle();
        let theoretical = total_tiles * beats_per_tile;
        assert!(
            cycles >= theoretical,
            "can never beat the shared serializer's physical minimum for {total_tiles} tiles: {cycles} < {theoretical}"
        );
        assert!(
            cycles <= theoretical + 10,
            "aggregate throughput across both contending VCs should match ONE shared serializer \
             ({beats_per_tile} cycles/tile sustained, {theoretical} total for {total_tiles} tiles) -- \
             a wrongly-independent-per-VC serializer would finish in roughly half this time \
             (got {cycles} cycles)"
        );
    }

    #[test]
    fn serdes_matches_ideal_behavior_when_the_link_is_wide_enough() {
        use crate::compiler::elasticy::topology::ChipTopology;
        // `width_bits >= tile_bits()` needs only 1 beat -- must deliver on
        // the exact same cycle as no `LinkModel` override at all (regression
        // safety for the existing `>=1 tile/cycle` case `NarrowLink` must
        // never touch).
        let deliver_cycle = |link: Option<Rc<dyn LinkModel>>| -> u64 {
            let mut sim = Simulation::new();
            let topo = ChipTopology::default();
            let mesh = Mesh::build_multichip(&mut sim, topo, link, None);
            let src = mesh.node_index(3, 3);
            let dst_loc = Location { x: 10, y: 3 };
            let dst = mesh.node_index(10, 3);
            let lane = mesh.inject_toward(src, dst_loc);
            lane.enq(pkt(7, dst_loc));
            lane.commit();
            let m = mesh.clone();
            let dst_deliver = m.deliver_vcs(dst)[0].clone();
            let ok = sim.run_until(80, || dst_deliver.not_empty());
            assert!(ok, "cross-chip packet delivered");
            sim.cycle()
        };

        let ideal_cycle = deliver_cycle(None);
        let wide: Option<Rc<dyn LinkModel>> = Some(Rc::new(NarrowLink {
            width_bits: 64,
            latency: 0,
        }));
        let wide_cycle = deliver_cycle(wide);
        assert_eq!(
            ideal_cycle, wide_cycle,
            "a link exactly as wide as a tile must behave identically to no SerDes at all"
        );
    }

    // ---- Part 2: backpressure audit regression tests --------------------
    //
    // The credit-less boundary must (a) impose NO upstream backpressure while
    // the receiver keeps draining -- there is no credit handshake and the
    // ingress absorbs unboundedly, so a source streaming across a boundary
    // never stalls on the boundary itself -- and (b) when the receiver DOES
    // jam, bound in-flight memory purely by the single named
    // `CROSS_CHIP_LINK_DEPTH` receive window, not by the on-chip credit depth
    // and not by any second, credit-like mechanism.

    #[test]
    fn creditless_boundary_never_stalls_a_source_while_the_receiver_drains() {
        use crate::compiler::elasticy::topology::ChipTopology;
        let mut sim = Simulation::new();
        let topo = ChipTopology::default();
        let mesh = Mesh::build_multichip(&mut sim, topo, None, None); // ideal link

        let src = mesh.node_index(3, 3); // chip 0 interior
        let dst_loc = Location { x: 10, y: 3 }; // chip 1 interior
        let dst = mesh.node_index(10, 3);
        let lane = mesh.inject_toward(src, dst_loc);
        let dst_deliver = mesh.deliver_vcs(dst)[0].clone();

        // Feed one flit per cycle for K cycles while draining the receiver
        // every cycle. If the boundary imposed any upstream backpressure, the
        // single-slot-per-cycle source lane would eventually refuse an enq.
        let k = 25usize;
        let mut offered = 0usize;
        let mut received = 0usize;
        for _ in 0..(k + 200) {
            if offered < k && lane.not_full() {
                lane.enq(pkt_on_port(offered as i64, dst_loc, 0));
                offered += 1;
            }
            lane.commit();
            sim.tick();
            if dst_deliver.not_empty() {
                dst_deliver.deq();
                dst_deliver.commit();
                received += 1;
            }
            if received >= k {
                break;
            }
        }
        assert_eq!(offered, k, "the source lane accepted every offered flit -- the credit-less boundary never backpressured it while the receiver drained");
        assert_eq!(
            received, k,
            "and every flit crossed the boundary and was delivered"
        );
    }

    #[test]
    fn a_jammed_boundary_receiver_bounds_in_flight_to_cross_chip_link_depth() {
        use crate::compiler::elasticy::topology::ChipTopology;
        let mut sim = Simulation::new();
        let topo = ChipTopology::default();
        // A latency link routes crossing flits through the `transit`
        // delay-line, whose per-destination occupancy is exactly the boundary
        // receive window we want to bound.
        let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(UniformLink::with_latency(5)));
        let mesh = Mesh::build_multichip(&mut sim, topo, link, None);

        let src = mesh.node_index(3, 3); // chip 0
        let dst_loc = Location { x: 10, y: 3 }; // chip 1 -- its deliver buffer is NEVER drained, jamming chip 1 back to the boundary
        let lane = mesh.inject_toward(src, dst_loc);

        for _ in 0..300 {
            if lane.not_full() {
                lane.enq(pkt_on_port(0, dst_loc, 0));
            }
            lane.commit();
            sim.tick();
        }

        // Group in-flight `transit` flits by destination buffer and take the
        // max: it must never exceed the boundary window, and (to prove the
        // window is the *binding* constraint, not merely never reached) it
        // must actually reach it for the jammed boundary buffer.
        let mut per_buf: std::collections::HashMap<usize, usize> = std::collections::HashMap::new();
        for t in mesh.transit.borrow().iter() {
            *per_buf.entry(t.dst_buf).or_default() += 1;
        }
        let max_in_flight = per_buf.values().copied().max().unwrap_or(0);
        assert!(
            max_in_flight <= CROSS_CHIP_LINK_DEPTH,
            "no boundary destination may exceed the CROSS_CHIP_LINK_DEPTH receive window (got {max_in_flight})"
        );
        assert_eq!(
            max_in_flight, CROSS_CHIP_LINK_DEPTH,
            "a fully-jammed receiver must saturate the window exactly -- proving CROSS_CHIP_LINK_DEPTH (not INTERCONNECT_CREDIT_SLOTS by coincidence, nor any credit count) is the single binding boundary bound"
        );
    }

    #[test]
    fn record_deliver_with_group_registration() {
        let mut sim = Simulation::new();
        let tracer = crate::compiler::elasticy::trace::Tracer::new();
        let mesh = Mesh::build_with_tracer(&mut sim, 3, 3, Some(tracer.clone()));
        let src = mesh.node_index(0, 0);
        let dst_loc = Location { x: 2, y: 2 };
        let dst = mesh.node_index(2, 2);

        // Register the destination group with ID 42
        mesh.register_group(dst_loc, 42);

        let lane = mesh.inject_toward(src, dst_loc);
        lane.enq(pkt(7, dst_loc));
        lane.commit();

        let m = mesh.clone();
        let dst_deliver = m.deliver_vcs(dst)[0].clone();
        let ok = sim.run_until(50, || dst_deliver.not_empty());
        assert!(ok, "packet should be delivered");
        assert_eq!(dst_deliver.first().target, dst_loc);

        // Verify that deliver event was recorded with the group ID
        let deliveries = tracer.deliveries();
        assert_eq!(
            deliveries.len(),
            1,
            "exactly one deliver event should have been recorded"
        );
        assert_eq!(deliveries[0].dst_group, 42, "deliver event should have correct group ID");
        assert_eq!(deliveries[0].dst_port, 0, "deliver event should have default port ID");
    }
}

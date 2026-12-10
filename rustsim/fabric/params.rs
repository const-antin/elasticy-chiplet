//! Port of `src/Parameters.bsv` — compile-time architecture parameters.
//!
//! The BSV design is currently configured with `TILE_SIZE = 1` and
//! `SCALAR_W = 1`, so a `Tile` is a single 1-bit scalar. These are kept as
//! constants so the rest of the port reads like the BSV.

/// `TILE_SIZE` — tiles are TILE_SIZE x TILE_SIZE scalars.
pub const TILE_SIZE: usize = 1;
/// `TILE_SIZE_SQUARE` — number of scalars in a tile.
pub const TILE_SIZE_SQUARE: usize = TILE_SIZE * TILE_SIZE;
/// `SCALAR_W` — bits per scalar (`Int#(SCALAR_W)`).
/// The BSV hardware uses 1 for the 1-bit accumulate configuration; set to 64
/// here so that the Rust sim exercises full i64 arithmetic (scalar_mask becomes
/// identity) and GEMM examples produce verifiable multi-bit results.
pub const SCALAR_W: u32 = 64;
/// `STOP_TOKEN_C` — bits in a StopToken (`UInt#(8)`).
pub const STOP_TOKEN_W: u32 = 8;

/// `SETS` — on-chip storage sets.
pub const SETS: usize = 128;
/// `FRAMES_PER_SET`.
pub const FRAMES_PER_SET: usize = 8;
/// `OFFCHIP_SETS`.
pub const OFFCHIP_SETS: usize = 1024;
/// `OFFCHIP_FRPS`.
pub const OFFCHIP_FRPS: usize = 8;
/// `MAX_ENTRIES` — total on-chip frames.
pub const MAX_ENTRIES: usize = FRAMES_PER_SET * SETS;

/// `GRID_N` — mesh size knob.
pub const GRID_N: usize = 4;
/// `NUM_PMUS_X`.
pub const NUM_PMUS_X: usize = GRID_N;
/// `NUM_PMUS_Y`.
pub const NUM_PMUS_Y: usize = 2 * GRID_N + 1;
/// `NUM_IO_X` / `NUM_IO_Y` — IO scheduler resource grid. `NUM_IO_X` is 2,
/// not 1, so the IO scheduler has a valid placement other than `(0,0)`,
/// which is reserved for scheduler control traffic (`Fabric::place`'s
/// assertion).
pub const NUM_IO_X: usize = 2;
pub const NUM_IO_Y: usize = 1;
/// `NUM_SCALAR_PCUS_X` / `NUM_SCALAR_PCUS_Y` — CU scheduler resource grid.
pub const NUM_SCALAR_PCUS_X: usize = GRID_N;
pub const NUM_SCALAR_PCUS_Y: usize = GRID_N;
/// `NUM_MMUS_X` / `NUM_MMUS_Y` — MMU scheduler resource grid.
pub const NUM_MMUS_X: usize = GRID_N;
pub const NUM_MMUS_Y: usize = GRID_N;

// ---- Multi-chip system parameters (`src/System/MultiChipSystem.bsv` +
// `src/System/ModernHeteroSystemImports.bsv`). ----
//
// The single-chip [`GRID_N`] above stays 4 (existing single-chip programs are
// authored against a 9x10 mesh). The multi-chip layout is described at runtime
// by a [`super::topology::ChipTopology`] (parameterizable to arbitrary chiplet
// arrays); these constants document the default `multichip-example` shape and
// derive the per-side edge-PMU counts.

/// Per-chip `GRID_N` used by the default multi-chip layout (chip = 7x8).
pub const MC_GRID_N: usize = 2;
/// `CHIPS_X` — chiplet columns in the default multi-chip grid.
pub const CHIPS_X: usize = 2;
/// `CHIPS_Y` — chiplet rows in the default multi-chip grid.
pub const CHIPS_Y: usize = 2;
/// `NUM_CHIPS`.
pub const NUM_CHIPS: usize = CHIPS_X * CHIPS_Y;
/// `HETERO_IC_WIDTH = 2N+3` for the default multi-chip per-chip fabric.
pub const HETERO_IC_WIDTH: usize = 2 * MC_GRID_N + 3;
/// `HETERO_IC_HEIGHT = 2N+4` for the default multi-chip per-chip fabric.
pub const HETERO_IC_HEIGHT: usize = 2 * MC_GRID_N + 4;
/// `TOTAL_IC_WIDTH` — full absolute mesh width across all chips.
pub const TOTAL_IC_WIDTH: usize = CHIPS_X * HETERO_IC_WIDTH;
/// `TOTAL_IC_HEIGHT` — full absolute mesh height across all chips.
pub const TOTAL_IC_HEIGHT: usize = CHIPS_Y * HETERO_IC_HEIGHT;
/// `NUM_INGRESS_PMU` — one passthrough-bufferize ingress per side (N,S,W,E).
pub const NUM_INGRESS_PMU: usize = 4;
/// `NUM_EGRESS_PMU` — one static-forwarder egress per side (N,S,W,E).
pub const NUM_EGRESS_PMU: usize = 4;
/// `NUM_EDGE_PMU`.
pub const NUM_EDGE_PMU: usize = NUM_INGRESS_PMU + NUM_EGRESS_PMU;

/// `BFS_DEPTH` — neighbor search depth.
pub const BFS_DEPTH: usize = 0; // Match hardware: spill only to off-chip.
/// `OFFCHIP_LATENCY` — cycles.
pub const OFFCHIP_LATENCY: usize = 4;

/// `NUM_PORTS` — physical FIFOs per element.
pub const NUM_PORTS: usize = 4;

/// `INGRESS_FIFO_DEPTH` — depth of the ingress a node's interconnect drains
/// into: **exactly one more than the number of credits that can be outstanding
/// toward that ingress.**
///
/// That is the load-bearing invariant. Credits bound how much the network may
/// have in flight toward an ingress, so an ingress of `credits + 1` can always
/// absorb it; the link input buffers therefore always drain, and a packet
/// waiting to be delivered can never sit in a shared link buffer holding up
/// traffic merely *transiting* this node.
///
/// The injection credit is end-to-end (spent when a port injects, returned only
/// when the packet leaves the network at its destination), and the graph is
/// single-producer per channel, so exactly one port can have packets in flight
/// toward a given ingress and it can have at most [`INTERCONNECT_CREDIT_SLOTS`]
/// of them. `credits + 1` is therefore sufficient, not merely a heuristic.
///
/// This was previously an unexamined `sim.fifo()` — [`bsv_runtime::fifo::
/// DEFAULT_DEPTH`] == 2 — against a 14-slot-per-link credit window, and that
/// mismatch is what made the mesh deadlockable. XY dimension-order routing is
/// deadlock-free only while destinations keep consuming; a join (e.g. a matmul
/// group) refuses input on one port until its other port advances, and with a
/// depth-2 ingress those refused packets backed up into the link input buffers.
/// Because `NUM_VC == NUM_PORTS` ties a VC to the destination *port index*, a
/// flow transiting a node shares a VC with a flow delivered there, so the
/// stalled join head-of-line blocked unrelated traffic and closed a wait cycle.
///
/// Applies to the mesh's per-VC `deliver` queues. The group's per-port `recvs`
/// is a *different* concern and uses [`GROUP_SKEW_DEPTH`]. Override with
/// `HWSIM_INGRESS_FIFO_DEPTH` to A/B against the old shallow behaviour.
pub const INGRESS_FIFO_DEPTH: usize = INTERCONNECT_CREDIT_SLOTS + 1;

/// `GROUP_SKEW_DEPTH` — depth of a *group's* per-port receive FIFO.
///
/// Distinct concern from [`INGRESS_FIFO_DEPTH`], which is a network property:
/// `credits + 1` is exactly what the mesh needs to never back up, and that is
/// what the mesh `deliver` queues use. This one absorbs an *application*
/// property instead -- the skew between the two inputs of a reconvergent join.
///
/// A join (e.g. `MATMUL_0PRE_0POST`) will not consume one operand until the
/// other arrives, so whatever buffering sits in front of it must cover the
/// production-rate difference between the two branches. Measured on
/// `full_decode_stitched/tile_d_32`, whose `g40` matmul holds one operand full
/// while the other is starved: 15 -> 31/110 groups drained, 127 -> 52/110,
/// 2048 -> **110/110 in 28k cycles**. The skew there simply exceeds any small
/// bound. `tile_d_512` is the same shape but wider and needs more still:
/// 2048 -> 56/108, 16384 -> **108/108 in 24k cycles**. That the required depth
/// scales with the design is the clearest sign this belongs in the compiler,
/// sized per join, rather than as one global constant.
///
/// This is standing in for `InsertExtraBufferizesPass`, which is meant to size
/// elastic buffering to the actual skew and is currently a stub returning its
/// input unchanged. Once that pass exists this can drop back to the hardware
/// FIFO depth. Until then a slow consumer is under-modelled, so cycle counts
/// on join-heavy designs are optimistic; override with `HWSIM_GROUP_SKEW_DEPTH`
/// (e.g. `=2`) to restore the shallow behaviour for a fidelity measurement.
pub const GROUP_SKEW_DEPTH: usize = 16384;

/// [`GROUP_SKEW_DEPTH`] with a `HWSIM_GROUP_SKEW_DEPTH` env override.
pub fn group_skew_depth() -> usize {
    std::env::var("HWSIM_GROUP_SKEW_DEPTH")
        .ok()
        .and_then(|s| s.parse::<usize>().ok())
        .filter(|&d| d >= 1)
        .unwrap_or(GROUP_SKEW_DEPTH)
}

/// [`INGRESS_FIFO_DEPTH`] with a `HWSIM_INGRESS_FIFO_DEPTH` env override.
pub fn ingress_fifo_depth() -> usize {
    std::env::var("HWSIM_INGRESS_FIFO_DEPTH")
        .ok()
        .and_then(|s| s.parse::<usize>().ok())
        .filter(|&d| d >= 1)
        .unwrap_or(INGRESS_FIFO_DEPTH)
}
/// `NUM_STAGES` — pipeline stages per tile.
pub const NUM_STAGES: usize = 4;

/// `NUM_THREADS` — hardware thread contexts (register banks) per operator.
/// Each operator hosts one register bank per thread; a [`bsv_runtime::SchedulerPolicy`]
/// picks which thread to service each cycle.
pub const NUM_THREADS: usize = 2;

/// `ReconfigFragmentBits` — payload width of a reconfig fragment.
pub const RECONFIG_FRAGMENT_BITS: usize = 8;

/// Ragged regfile geometry.
pub const NUM_RAGGED_STREAM_IDS: usize = 32;
pub const RAGGED_ENTRIES: usize = 64;
pub const RAGGED_WIDTH: usize = 16;

/// SelectGen regfile geometry.
pub const NUM_SELECTGEN_STREAM_IDS: usize = 32;
pub const SELECTGEN_ENTRIES: usize = 128;
pub const SELECTGEN_CHUNK_BITS: usize = 8;

/// `MAX_STREAM_IDS_PER_TYPE`.
// Default CHIPLET_SYSTEM scheduler capacity; payload SRAM is independent.
pub const MAX_STREAM_IDS_PER_TYPE: usize = 16;

/// `MAX_SCAN_CONTEXTS` — hardware bound on `Select`'s independent control
/// contexts (one per hardware sub-tile of a `Scan`'s carried state; see
/// `docs/scan-multi-subtile-state-design.md` §6). Bounds the BSV register
/// vector in `Select.bsv`, which costs one phase bit per context; the step
/// index and trip count are shared across a round rather than banked, so
/// this is the only per-context cost. 256 covers a full-size attention
/// accumulator (a `[32, 64]` state at 4x4 hardware tiles folds to
/// 8 x 16 = 128 sub-tiles). The downtiler asserts a graph's fold fits; the
/// sims size their context state from the config, so only the BSV needs the
/// bound.
pub const MAX_SCAN_CONTEXTS: usize = 256;

/// Config-side fan-in / partition caps (`src/SCU/Configs.bsv`).
pub const MAX_PARTITION: usize = 128;
pub const MAX_FANIN: usize = 4;
pub const REASSEMBLE_MAX_NUM_INPUTS: usize = 4;
pub const REASSEMBLE_MAX_NUM_OUTPUTS: usize = 4;
pub const MAX_ORDER_LEVEL: usize = MAX_STREAM_IDS_PER_TYPE - 1;

/// Interconnect coordinate bounds.
pub const IC_MAX_WIDTH: usize = 15;
pub const IC_MAX_HEIGHT: usize = 15;

/// `INTERCONNECT_CREDIT_SLOTS` — per-VC credit capacity on each directed link
/// (`Interconnect.bsv`'s `CreditCount = UInt#(4)` token bucket size).
pub const INTERCONNECT_CREDIT_SLOTS: usize = 14;

/// `CROSS_CHIP_LINK_DEPTH` — the receive-window depth of a **chip-boundary**
/// link, i.e. how many un-drained flits a boundary hop may have outstanding
/// toward one destination buffer before it backpressures the sender. This is
/// the *single, named* quantity that governs cross-chip backpressure, kept
/// separate from [`INTERCONNECT_CREDIT_SLOTS`] (the on-chip per-VC credit
/// depth) precisely so the two are never conflated: an on-chip hop's
/// backpressure is credit-based, a boundary hop's is this bounded receive
/// window (the boundary is credit-*less* — no credit is ever spent or
/// returned across it; see [`crate::interconnect`]'s backpressure audit).
///
/// It is the Rust analogue of BSV's `mkVCEdgeFifoLink` FIFO depth
/// (`src/System/MultiChipSystem.bsv`): in BSV the boundary is a small
/// `mkPipelineFIFOF`, so the two sims model boundary backpressure with the
/// *same* mechanism (a bounded receive FIFO) rather than two divergent
/// implicit ones. Set equal to [`INTERCONNECT_CREDIT_SLOTS`] today (behaviour
/// unchanged); this is the one knob to turn if exact BSV depth-parity (a
/// depth-2 pipeline FIFO) is ever wanted. Because the cross-chip ingress
/// absorbs unboundedly (`BufferizeConfig::passthrough`), this window never
/// actually fills in normal operation — it only bounds memory for a stalled
/// receiver, and (once a coarse backpressure signal exists) marks where
/// boundary backpressure would begin to propagate upstream.
pub const CROSS_CHIP_LINK_DEPTH: usize = INTERCONNECT_CREDIT_SLOTS;
/// `NUM_VC` — virtual channels per link. BSV ties this to `NUM_PORTS`
/// (`VCID = Bit#(TLog#(NUM_PORTS))`): one VC per logical port.
pub const NUM_VC: usize = NUM_PORTS;

/// Mask `v` to a signed `SCALAR_W`-bit value (sign-extended).
#[inline]
pub fn scalar_mask(v: i64) -> i64 {
    let shift = 64 - SCALAR_W;
    (v << shift) >> shift
}

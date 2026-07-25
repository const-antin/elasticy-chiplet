//! Shared helpers for the `tests/scaling/` suite: topology builders, generic
//! multi-hop chain wiring (source -> egress -> [ingress -> egress]* -> ingress
//! -> consumer, mirroring `tests/multichip.rs`'s hand-wired programs but
//! parameterized over an arbitrary [`ChipTopology`] and hop path), and the
//! small value-stream helpers every tier's programs use to assert exact
//! (not just count-based) correctness.

#![allow(dead_code)]

use elasticy::configs::{
    ArLinearConfig, BufferizeConfig, Opcode, PrinterConfig, ReconfigurableAnyConfig,
    ReconfigurableComputeUnitConfig as Cu, ReconfigurableIoUnitConfig,
    ReconfigurableMetaUnitConfig as Mu, UnaryMapConfig,
};
use elasticy::groups::{
    EgressForwarder, EgressForwarderConfig, EgressTarget, Io3Meta, Io3MetaConfig, Pmu3MetaCompute,
    Pmu3MetaComputeConfig,
};
use elasticy::interconnect::LinkModel;
use elasticy::multichip::MultiChipSystem;
use elasticy::params::NUM_PORTS;
use elasticy::topology::{ChipTopology, Edge};
use elasticy::types::{
    ChannelMessage, ChannelMessageBody, ComputeType, Data, GlobalPortID, Location, StreamID,
};
use std::rc::Rc;

// ---------------------------------------------------------------------------
// Topologies
// ---------------------------------------------------------------------------

/// 2x2 chips, `GRID_N=2` per chip -- the BSV `multichip-example` default.
pub fn topo_2x2() -> ChipTopology {
    ChipTopology::default()
}

/// 2 wide x 4 tall chips, same per-chip `GRID_N=2`: a taller stack exercising
/// three vertical boundaries in one chain instead of one.
pub fn topo_2x4() -> ChipTopology {
    ChipTopology::new(2, 2, 4)
}

/// Two 2x2 "packages" side by side: a flat 4x2 chip grid (row-major chip
/// index = `cy*4+cx`), split into package 0 (`cx` in `0..2`) and package 1
/// (`cx` in `2..4`) by [`HierarchicalLink`]'s `package_width`. There's no
/// separate "package" concept in [`ChipTopology`] itself -- a hierarchy is
/// just a flat chip grid plus a [`LinkModel`] that treats some boundaries
/// differently based on which chips they connect, exactly like real
/// packaging (same-package traces vs. cross-package interposer/cable links).
pub fn topo_hierarchical() -> ChipTopology {
    ChipTopology::new(2, 4, 2)
}

/// A [`LinkModel`] that charges a different latency/bandwidth depending on
/// whether the two chips a boundary hop connects sit in the same package or
/// different ones -- the seam for modelling a hierarchy (same-package links
/// faster/wider than cross-package ones) without any interconnect engine
/// changes: [`LinkModel::latency`]/[`LinkModel::bandwidth`] already take
/// `(src_chip, dst_chip)`, so classifying them by package is purely a test-
/// harness concern.
pub struct HierarchicalLink {
    /// Chips per package along the X axis (must divide `chips_x` evenly).
    pub package_width: usize,
    pub chips_x: usize,
    pub intra_latency: u32,
    pub intra_bandwidth: u32,
    pub inter_latency: u32,
    pub inter_bandwidth: u32,
}
impl HierarchicalLink {
    fn package_of(&self, chip: usize) -> usize {
        (chip % self.chips_x) / self.package_width
    }
    fn same_package(&self, src_chip: usize, dst_chip: usize) -> bool {
        self.package_of(src_chip) == self.package_of(dst_chip)
    }
}
impl LinkModel for HierarchicalLink {
    fn latency(&self, src_chip: usize, dst_chip: usize) -> u32 {
        if self.same_package(src_chip, dst_chip) {
            self.intra_latency
        } else {
            self.inter_latency
        }
    }
    fn bandwidth(&self, src_chip: usize, dst_chip: usize) -> u32 {
        if self.same_package(src_chip, dst_chip) {
            self.intra_bandwidth
        } else {
            self.inter_bandwidth
        }
    }
}

// ---------------------------------------------------------------------------
// Value-stream helpers (shared by every tier's programs)
// ---------------------------------------------------------------------------

/// AR_Linear reading `n` dims of extent 2 (=> `2^n` elements), stride `s`
/// each: element value = `s` * (number of index dims currently at 1), emitted
/// in standard binary-counter order (dim 0 = MSB, last active dim = LSB).
pub fn ar_linear_pow2_scaled(n: usize, s: i64) -> ArLinearConfig {
    let mut out_shape = [0u32; 8];
    let mut stride = [0i64; 8];
    for i in 0..n {
        out_shape[i] = 2;
        stride[i] = s;
    }
    ArLinearConfig {
        output_idx: 0,
        out_shape,
        stride,
        ragged: [false; 8],
        ragged_extents: Default::default(),
    }
}

pub fn ar_linear_pow2(n: usize) -> ArLinearConfig {
    ar_linear_pow2_scaled(n, 8)
}

/// The exact, in-order value sequence `ar_linear_pow2_scaled(n, s)` produces:
/// `s * popcount(i)` for `i` in `0..2^n`.
pub fn expected_pow2(n: usize, s: i64) -> Vec<i64> {
    (0u32..(1 << n))
        .map(|i| s * i.count_ones() as i64)
        .collect()
}

/// Run `chain` until its printer log has `expect_count` entries (or `budget`
/// cycles elapse), then decode and return the delivered values. Consumes
/// `chain` so the borrow of `printer_log` can't outlive this call -- prefer
/// this over manually calling `chain.sim.run_until` + `log_values` at each
/// call site, which needs an extra `let` binding to appease the borrow
/// checker (the final `Ref` temporary otherwise gets dropped mid-expression
/// while `chain`'s fields are being torn down).
pub fn run_chain(chain: Chain, expect_count: usize, budget: u64) -> (bool, Vec<i64>) {
    let mut sim = chain.sim;
    let ok = sim.run_until(budget, || chain.printer_log.borrow().len() >= expect_count);
    let values = log_values(&chain.printer_log.borrow());
    (ok, values)
}

/// Decode a printer log's `Data::Tile` payloads into their scalar values, in
/// arrival order.
pub fn log_values(log: &[ChannelMessage]) -> Vec<i64> {
    log.iter()
        .map(|m| match &m.body {
            ChannelMessageBody::Inner((Data::Tile(t), _, _, _)) => t.vals[0],
            other => panic!("expected an Inner Tile message, got {other:?}"),
        })
        .collect()
}

pub fn gpid(id: u32, ct: ComputeType, pid: u32) -> GlobalPortID {
    GlobalPortID {
        sid: StreamID {
            id,
            compute_type: ct,
        },
        pid,
    }
}

pub fn targets1(t: GlobalPortID) -> [Option<GlobalPortID>; NUM_PORTS] {
    target_at(0, t)
}

pub fn target_at(port: usize, t: GlobalPortID) -> [Option<GlobalPortID>; NUM_PORTS] {
    let mut a = [None; NUM_PORTS];
    a[port] = Some(t);
    a
}

pub fn eg_targets1(gpid: GlobalPortID, loc: Location) -> [Option<EgressTarget>; NUM_PORTS] {
    let mut a = [None; NUM_PORTS];
    a[0] = Some(EgressTarget { gpid, loc });
    a
}

pub fn bufferize_passthrough() -> BufferizeConfig {
    BufferizeConfig {
        data_input_idx: 0,
        rank: 0,
        storage_limit: 4096,
        token_output_idx: 1,
        token_input_idx: 1,
        data_output_idx: 0,
        evict_priority: None,
        accum_rank: None,
        self_loop_repeat: 0,
        self_loop_promotes: false,
        parallel: None,
        accum_reduces_t_st_level: false,
        token_promotes_t_st_level: false,
        passthrough: true,
    }
}

pub fn bufferize_passthrough_out(data_output_idx: usize) -> BufferizeConfig {
    BufferizeConfig {
        data_output_idx,
        ..bufferize_passthrough()
    }
}

// ---------------------------------------------------------------------------
// Generic topology walking
// ---------------------------------------------------------------------------

pub fn opposite_edge(e: Edge) -> Edge {
    match e {
        Edge::North => Edge::South,
        Edge::South => Edge::North,
        Edge::West => Edge::East,
        Edge::East => Edge::West,
    }
}

/// The chip index one step from `chip` in `edge`'s direction, or `None` if
/// that would fall outside the `chips_x x chips_y` grid.
pub fn neighbor_chip(topo: &ChipTopology, chip: usize, edge: Edge) -> Option<usize> {
    let (cx, cy) = topo.chip_xy(chip);
    let (ncx, ncy): (i64, i64) = match edge {
        Edge::North => (cx as i64, cy as i64 - 1),
        Edge::South => (cx as i64, cy as i64 + 1),
        Edge::West => (cx as i64 - 1, cy as i64),
        Edge::East => (cx as i64 + 1, cy as i64),
    };
    if ncx < 0 || ncy < 0 || ncx as usize >= topo.chips_x || ncy as usize >= topo.chips_y {
        None
    } else {
        Some(ncy as usize * topo.chips_x + ncx as usize)
    }
}

/// Walk `edges` starting at `start_chip`, returning the full chip-index path
/// (length `edges.len() + 1`). Panics (test bug, not sim bug) if any hop
/// steps off the grid.
pub fn chip_path(topo: &ChipTopology, start_chip: usize, edges: &[Edge]) -> Vec<usize> {
    let mut path = vec![start_chip];
    let mut cur = start_chip;
    for &e in edges {
        cur = neighbor_chip(topo, cur, e).expect("chip_path: hop stepped off the chip grid");
        path.push(cur);
    }
    path
}

// ---------------------------------------------------------------------------
// Generic relay chain: source -> egress -> [ingress -> egress]* -> ingress -> consumer
// ---------------------------------------------------------------------------

/// One end-to-end streamed chain across `edges.len()` chip boundaries,
/// starting at `start_chip`'s interior and ending at the final chip's
/// interior consumer/printer. Mirrors `tests/multichip.rs`'s hand-wired
/// Overlap/Vertical/Diamond-relay pattern, generalized to any hop path on any
/// [`ChipTopology`]. `stride` and `n_dims` size the streamed AR_Linear source
/// (`2^n_dims` elements, values `stride * popcount(i)`); callers assert
/// against [`expected_pow2`].
pub struct Chain {
    pub sim: bsv_runtime::Simulation,
    pub sys: MultiChipSystem,
    pub printer_log: Rc<std::cell::RefCell<Vec<ChannelMessage>>>,
    /// Every placed group's own `Rc` handle, kept alive for the chain's
    /// lifetime. Some internal wiring holds only a `Weak` back-reference to
    /// its owning group, so dropping the caller's last strong `Rc` (e.g. by
    /// only keeping `printer_log` and letting `source`/`egress`/`ingress`
    /// fall out of scope) silently stops that group's traffic -- not a
    /// panic, just delivered==0, which is exactly why every group handle
    /// `build_chain` constructs is threaded all the way out here.
    _groups: Vec<Rc<dyn std::any::Any>>,
}

/// `compute_at` applies a `UnaryMap(opc)` at the given hop indices' ingress
/// (in place of a bare passthrough), transforming the data as it relays --
/// e.g. `&[(0, Opcode::SquareBf16)]` squares every element right after the
/// first boundary crossing. Empty slice = every hop is a plain forward,
/// exactly like [`build_chain`]'s original behavior.
pub fn build_chain(
    topo: ChipTopology,
    link: Option<Rc<dyn LinkModel>>,
    start_chip: usize,
    edges: &[Edge],
    n_dims: usize,
    stride: i64,
    compute_at: &[(usize, Opcode)],
) -> Chain {
    let mut sim = bsv_runtime::Simulation::new();
    let sys = MultiChipSystem::build(&mut sim, topo, link);
    let (printer_log, groups) = wire_chain(
        &mut sim, &sys, topo, 0, start_chip, edges, n_dims, stride, compute_at,
    );
    sys.start();
    Chain {
        sim,
        sys,
        printer_log,
        _groups: groups,
    }
}

/// Two independent chains sharing one mesh -- for tests that need to
/// saturate one boundary while observing an unrelated one stays unaffected.
/// `id_base` in each `wire_chain` call keeps the two chains' `StreamID`s from
/// colliding (1000 apart is far more than either chain could ever use).
pub struct TwoChains {
    pub sim: bsv_runtime::Simulation,
    pub sys: MultiChipSystem,
    pub printer_log_a: Rc<std::cell::RefCell<Vec<ChannelMessage>>>,
    pub printer_log_b: Rc<std::cell::RefCell<Vec<ChannelMessage>>>,
    _groups: Vec<Rc<dyn std::any::Any>>,
}

#[allow(clippy::too_many_arguments)]
pub fn build_two_chains(
    topo: ChipTopology,
    link: Option<Rc<dyn LinkModel>>,
    start_a: usize,
    edges_a: &[Edge],
    start_b: usize,
    edges_b: &[Edge],
    n_dims: usize,
    stride: i64,
) -> TwoChains {
    let mut sim = bsv_runtime::Simulation::new();
    let sys = MultiChipSystem::build(&mut sim, topo, link);
    let (printer_log_a, mut groups) = wire_chain(
        &mut sim,
        &sys,
        topo,
        0,
        start_a,
        edges_a,
        n_dims,
        stride,
        &[],
    );
    let (printer_log_b, groups_b) = wire_chain(
        &mut sim,
        &sys,
        topo,
        1000,
        start_b,
        edges_b,
        n_dims,
        stride,
        &[],
    );
    groups.extend(groups_b);
    sys.start();
    TwoChains {
        sim,
        sys,
        printer_log_a,
        printer_log_b,
        _groups: groups,
    }
}

#[allow(clippy::too_many_arguments)]
fn wire_chain(
    sim: &mut bsv_runtime::Simulation,
    sys: &MultiChipSystem,
    topo: ChipTopology,
    id_base: u32,
    start_chip: usize,
    edges: &[Edge],
    n_dims: usize,
    stride: i64,
    compute_at: &[(usize, Opcode)],
) -> (
    Rc<std::cell::RefCell<Vec<ChannelMessage>>>,
    Vec<Rc<dyn std::any::Any>>,
) {
    assert!(!edges.is_empty(), "wire_chain needs at least one hop");
    let path = chip_path(&topo, start_chip, edges);
    let n_hops = edges.len();

    let src_loc = topo.interior_loc(path[0], 2, 1);
    let source = Io3Meta::build(sim);
    sys.place(
        sim,
        src_loc,
        source.recvs.clone(),
        source.sends.clone(),
        source.id.clone(),
    );

    // One (egress, ingress) pair per hop; ingress[i] (except the last)
    // immediately forwards to egress[i+1] (the Diamond test's relay
    // pattern), and the final ingress feeds the interior consumer.
    let mut eg_locs = Vec::with_capacity(n_hops);
    let mut in_locs = Vec::with_capacity(n_hops);
    let mut egresses = Vec::with_capacity(n_hops);
    let mut ingresses = Vec::with_capacity(n_hops);
    for (i, &e) in edges.iter().enumerate() {
        let eg_loc = topo.egress_loc(path[i], e);
        let eg = EgressForwarder::build(sim);
        sys.place_egress(sim, eg_loc, &eg);
        eg_locs.push(eg_loc);
        egresses.push(eg);

        let in_loc = topo.ingress_loc(path[i + 1], opposite_edge(e));
        let ing = Pmu3MetaCompute::build(sim);
        sys.place(
            sim,
            in_loc,
            ing.recvs.clone(),
            ing.sends.clone(),
            ing.id.clone(),
        );
        in_locs.push(in_loc);
        ingresses.push(ing);
    }

    let consumer_loc = topo.interior_loc(*path.last().unwrap(), 2, 1);
    let consumer = Pmu3MetaCompute::build(sim);
    sys.place(
        sim,
        consumer_loc,
        consumer.recvs.clone(),
        consumer.sends.clone(),
        consumer.id.clone(),
    );

    // Precompute every group's StreamID up front so target-referencing
    // dispatches never depend on dispatch call order. `id_base` keeps two
    // chains sharing one mesh (see `build_two_chains`) from colliding.
    let source_id = id_base;
    let egress_ids: Vec<u32> = (0..n_hops).map(|i| id_base + 1 + 2 * i as u32).collect();
    let ingress_ids: Vec<u32> = (0..n_hops).map(|i| id_base + 2 + 2 * i as u32).collect();
    let consumer_id = id_base + 1 + 2 * n_hops as u32;

    sys.dispatch(
        ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
            id: StreamID {
                id: source_id,
                compute_type: ComputeType::IO,
            },
            targets: targets1(gpid(egress_ids[0], ComputeType::PMU, 0)),
            io1: Some(ReconfigurableIoUnitConfig::ArLinear(ar_linear_pow2_scaled(
                n_dims, stride,
            ))),
            mu1: None,
            mu2: None,
            mu3: None,
            placement: Some(src_loc),
            order_index: 0,
        }),
        true,
    );

    for i in 0..n_hops {
        sys.dispatch(
            ReconfigurableAnyConfig::EgressForwarder(EgressForwarderConfig {
                id: StreamID {
                    id: egress_ids[i],
                    compute_type: ComputeType::PMU,
                },
                targets: eg_targets1(gpid(ingress_ids[i], ComputeType::PMU, 0), in_locs[i]),
                forward_target: [None; NUM_PORTS],
                placement: Some(eg_locs[i]),
                order_index: 0,
            }),
            true,
        );

        let downstream = if i + 1 < n_hops {
            egress_ids[i + 1]
        } else {
            consumer_id
        };
        let cu1 = compute_at
            .iter()
            .find(|(hop, _)| *hop == i)
            .map(|(_, opc)| {
                Cu::UnaryMap(UnaryMapConfig {
                    opc: *opc,
                    input_idx: 0,
                    output_idx: 0,
                })
            });
        sys.dispatch(
            ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
                id: StreamID {
                    id: ingress_ids[i],
                    compute_type: ComputeType::PMU,
                },
                targets: targets1(gpid(downstream, ComputeType::PMU, 0)),
                pmu1: Some(bufferize_passthrough()),
                mu1: None,
                mu2: None,
                mu3: None,
                cu1,
                placement: Some(in_locs[i]),
                order_index: 0,
            }),
            true,
        );
    }

    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: StreamID {
                id: consumer_id,
                compute_type: ComputeType::PMU,
            },
            targets: [None; NUM_PORTS],
            pmu1: None,
            mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
            mu2: None,
            mu3: None,
            cu1: None,
            placement: Some(consumer_loc),
            order_index: 0,
        }),
        false,
    );

    {
        let g = source.clone();
        sys.wire_done(sim, ComputeType::IO, src_loc, move || g.is_done());
    }
    for i in 0..n_hops {
        let g = egresses[i].clone();
        sys.wire_done(sim, ComputeType::PMU, eg_locs[i], move || g.is_done());
        let g = ingresses[i].clone();
        sys.wire_done(sim, ComputeType::PMU, in_locs[i], move || g.is_done());
    }

    let printer_log = consumer.printer_log.clone();
    let mut groups: Vec<Rc<dyn std::any::Any>> = vec![
        source as Rc<dyn std::any::Any>,
        consumer as Rc<dyn std::any::Any>,
    ];
    groups.extend(egresses.into_iter().map(|g| g as Rc<dyn std::any::Any>));
    groups.extend(ingresses.into_iter().map(|g| g as Rc<dyn std::any::Any>));
    (printer_log, groups)
}

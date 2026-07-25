//! Tier 4: real compute in the path of a cross-chip stream, not just
//! forwarding. Builds on tier 1's chain wiring by inserting a `UnaryMap`
//! compute stage at a relay's `cu1` (`common::build_chain`'s `compute_at`),
//! and on `multichip.rs`'s Diamond convergence shape for the harder case:
//! two chips each compute a local partial result, forward it across a
//! boundary, and a `BinaryMap` combines the two partial results into one
//! final reduction -- the credit-less-boundary analogue of a distributed
//! matmul's split-K partial-sum reduction, without needing PMU/Accum
//! rank-matching subtlety to get the shape across.

use crate::common::*;
use elasticy::configs::{
    BinaryMapConfig, BufferizeConfig, Opcode, PrinterConfig, ReconfigurableAnyConfig,
    ReconfigurableComputeUnitConfig as Cu, ReconfigurableIoUnitConfig,
    ReconfigurableMetaUnitConfig as Mu,
};
use elasticy::groups::{
    ComputeDirect, ComputeDirectConfig, EgressForwarder, EgressForwarderConfig, Io3Meta,
    Io3MetaConfig, Pmu3MetaCompute, Pmu3MetaComputeConfig,
};
use elasticy::multichip::MultiChipSystem;
use elasticy::params::NUM_PORTS;
use elasticy::topology::{ChipTopology, Edge};
use elasticy::types::{ChannelMessageBody, ComputeType, Data, GlobalPortID, Location, StreamID};

const N_DIMS: usize = 5; // 32 elements
const STRIDE: i64 = 8;

// ---------------------------------------------------------------------------
// Simple: one compute stage embedded in an otherwise-plain cross-chip chain.
// ---------------------------------------------------------------------------

/// chip0 -> [relay squares the value] -> chip1, on 2x2. Proves a `UnaryMap`
/// composes correctly with the credit-less boundary, not just a bare
/// passthrough -- the minimal "compute that spans chips" case.
#[test]
fn compute_embedded_in_a_single_hop_chain_squares_every_element() {
    let chain = build_chain(
        topo_2x2(),
        None,
        0,
        &[Edge::East],
        N_DIMS,
        STRIDE,
        &[(0, Opcode::SquareBf16)],
    );
    let (ok, got) = run_chain(chain, 32, 8000);
    assert!(
        ok,
        "should still deliver all 32 (squared) elements; got {}",
        got.len()
    );
    let expected: Vec<i64> = expected_pow2(N_DIMS, STRIDE)
        .into_iter()
        .map(|v| v * v)
        .collect();
    assert_eq!(
        got, expected,
        "the relay's UnaryMap(Square) should have transformed every element in place"
    );
}

/// Same compute, but the chain now crosses two boundaries (chip0->chip1
/// intra-hop relay does the squaring, chip1->chip3 is a second, plain hop) --
/// scaling the single-compute-stage case to more hops than just one.
#[test]
fn compute_embedded_partway_through_a_two_hop_chain() {
    let chain = build_chain(
        topo_2x2(),
        None,
        0,
        &[Edge::East, Edge::South],
        N_DIMS,
        STRIDE,
        &[(0, Opcode::SquareBf16)],
    );
    let (ok, got) = run_chain(chain, 32, 12000);
    assert!(
        ok,
        "should still deliver all 32 (squared) elements; got {}",
        got.len()
    );
    let expected: Vec<i64> = expected_pow2(N_DIMS, STRIDE)
        .into_iter()
        .map(|v| v * v)
        .collect();
    assert_eq!(got, expected);
}

// ---------------------------------------------------------------------------
// Harder: two chips each compute a local partial result, converge via ADD.
// ---------------------------------------------------------------------------

/// Two branches, each: IO source -> egress -> chip relay (squares the value)
/// -> a *second*, local egress -> ingress on the accumulator's chip -> port
/// 1 (branch A) / port 2 (branch B) of a `BinaryMap` ADD -> printer. Mirrors
/// `multichip.rs`'s Diamond convergence exactly (same chip/location layout),
/// with the relay's plain passthrough swapped for a `UnaryMap(Square)`.
///
/// The extra local-egress hop per branch is load-bearing, not incidental: an
/// ordinary placed group's `OutputHandshake` only ever resolves against its
/// *own* chip's schedulers (each chip owns an independent scheduler set), so
/// a relay cannot target a resource on a different chip directly -- only a
/// static `EgressForwarder` can leave the chip. Skipping this hop (having
/// the relay target the accumulator directly) silently parks the relay's
/// request forever: no panic, is_done() never flips true.
#[test]
fn two_chips_compute_partial_results_that_converge_via_add() {
    let topo = ChipTopology::default(); // 2x2
    let mut sim = bsv_runtime::Simulation::new();
    let sys = MultiChipSystem::build(&mut sim, topo, None);

    // Branch A: chip0 -> egress E -> chip1 relay (squares) -> egress S -> chip3 ingress N -> acc port 1.
    // Branch B: chip0 -> egress S -> chip2 relay (squares) -> egress E -> chip3 ingress W -> acc port 2.
    let io_a_loc = topo.interior_loc(0, 2, 1);
    let io_b_loc = topo.interior_loc(0, 4, 1);
    let c0_eg_e = topo.egress_loc(0, Edge::East);
    let c0_eg_s = topo.egress_loc(0, Edge::South);
    let c1_in_w = topo.ingress_loc(1, Edge::West);
    let c1_eg_s = topo.egress_loc(1, Edge::South);
    let c2_in_n = topo.ingress_loc(2, Edge::North);
    let c2_eg_e = topo.egress_loc(2, Edge::East);
    let c3_in_n = topo.ingress_loc(3, Edge::North);
    let c3_in_w = topo.ingress_loc(3, Edge::West);
    let acc_loc = topo.interior_loc(3, 2, 1);
    let printer_loc = topo.interior_loc(3, 2, 2);

    let io_a = Io3Meta::build(&mut sim);
    let io_b = Io3Meta::build(&mut sim);
    let eg_a1 = EgressForwarder::build(&mut sim); // chip0 -> chip1
    let eg_b1 = EgressForwarder::build(&mut sim); // chip0 -> chip2
    let relay_a = Pmu3MetaCompute::build(&mut sim); // chip1: squares, then relays
    let eg_a2 = EgressForwarder::build(&mut sim); // chip1 -> chip3
    let relay_b = Pmu3MetaCompute::build(&mut sim); // chip2: squares, then relays
    let eg_b2 = EgressForwarder::build(&mut sim); // chip2 -> chip3
    let ing_a = Pmu3MetaCompute::build(&mut sim); // chip3: feeds acc port 1
    let ing_b = Pmu3MetaCompute::build(&mut sim); // chip3: feeds acc port 2
    let acc = ComputeDirect::build(&mut sim);
    let printer = Pmu3MetaCompute::build(&mut sim);

    sys.place(
        &mut sim,
        io_a_loc,
        io_a.recvs.clone(),
        io_a.sends.clone(),
        io_a.id.clone(),
    );
    sys.place(
        &mut sim,
        io_b_loc,
        io_b.recvs.clone(),
        io_b.sends.clone(),
        io_b.id.clone(),
    );
    sys.place_egress(&mut sim, c0_eg_e, &eg_a1);
    sys.place_egress(&mut sim, c0_eg_s, &eg_b1);
    sys.place(
        &mut sim,
        c1_in_w,
        relay_a.recvs.clone(),
        relay_a.sends.clone(),
        relay_a.id.clone(),
    );
    sys.place_egress(&mut sim, c1_eg_s, &eg_a2);
    sys.place(
        &mut sim,
        c2_in_n,
        relay_b.recvs.clone(),
        relay_b.sends.clone(),
        relay_b.id.clone(),
    );
    sys.place_egress(&mut sim, c2_eg_e, &eg_b2);
    sys.place(
        &mut sim,
        c3_in_n,
        ing_a.recvs.clone(),
        ing_a.sends.clone(),
        ing_a.id.clone(),
    );
    sys.place(
        &mut sim,
        c3_in_w,
        ing_b.recvs.clone(),
        ing_b.sends.clone(),
        ing_b.id.clone(),
    );
    sys.place(
        &mut sim,
        acc_loc,
        acc.recvs.clone(),
        acc.sends.clone(),
        acc.id.clone(),
    );
    sys.place(
        &mut sim,
        printer_loc,
        printer.recvs.clone(),
        printer.sends.clone(),
        printer.id.clone(),
    );

    fn gpid(id: u32, ct: ComputeType, pid: u32) -> GlobalPortID {
        GlobalPortID {
            sid: StreamID {
                id,
                compute_type: ct,
            },
            pid,
        }
    }
    fn target_at(port: usize, t: GlobalPortID) -> [Option<GlobalPortID>; NUM_PORTS] {
        let mut a = [None; NUM_PORTS];
        a[port] = Some(t);
        a
    }
    fn eg_targets1(
        gpid: GlobalPortID,
        loc: Location,
    ) -> [Option<elasticy::groups::EgressTarget>; NUM_PORTS] {
        let mut a = [None; NUM_PORTS];
        a[0] = Some(elasticy::groups::EgressTarget { gpid, loc });
        a
    }
    fn passthrough_out(data_output_idx: usize) -> BufferizeConfig {
        BufferizeConfig {
            data_output_idx,
            ..bufferize_passthrough()
        }
    }

    // Stream IDs: io_a=0 io_b=1 eg_a1=2 eg_b1=3 relay_a=4 relay_b=5
    //             eg_a2=6 eg_b2=7 ing_a=8 ing_b=9 acc=10 printer=11.
    sys.dispatch(
        ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
            id: StreamID {
                id: 0,
                compute_type: ComputeType::IO,
            },
            targets: target_at(0, gpid(2, ComputeType::PMU, 0)),
            io1: Some(ReconfigurableIoUnitConfig::ArLinear(ar_linear_pow2_scaled(
                N_DIMS, STRIDE,
            ))),
            mu1: None,
            mu2: None,
            mu3: None,
            placement: Some(io_a_loc),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
            id: StreamID {
                id: 1,
                compute_type: ComputeType::IO,
            },
            targets: target_at(0, gpid(3, ComputeType::PMU, 0)),
            io1: Some(ReconfigurableIoUnitConfig::ArLinear(ar_linear_pow2_scaled(
                N_DIMS, STRIDE,
            ))),
            mu1: None,
            mu2: None,
            mu3: None,
            placement: Some(io_b_loc),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::EgressForwarder(EgressForwarderConfig {
            id: StreamID {
                id: 2,
                compute_type: ComputeType::PMU,
            },
            targets: eg_targets1(gpid(4, ComputeType::PMU, 0), c1_in_w),
            forward_target: [None; NUM_PORTS],
            placement: Some(c0_eg_e),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::EgressForwarder(EgressForwarderConfig {
            id: StreamID {
                id: 3,
                compute_type: ComputeType::PMU,
            },
            targets: eg_targets1(gpid(5, ComputeType::PMU, 0), c2_in_n),
            forward_target: [None; NUM_PORTS],
            placement: Some(c0_eg_s),
            order_index: 0,
        }),
        true,
    );
    // Each relay squares its branch's value, then forwards to its chip's own
    // local egress (never directly to the remote accumulator).
    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: StreamID {
                id: 4,
                compute_type: ComputeType::PMU,
            },
            targets: target_at(0, gpid(6, ComputeType::PMU, 0)),
            pmu1: Some(passthrough_out(0)),
            mu1: None,
            mu2: None,
            mu3: None,
            cu1: Some(Cu::UnaryMap(elasticy::configs::UnaryMapConfig {
                opc: Opcode::SquareBf16,
                input_idx: 0,
                output_idx: 0,
            })),
            placement: Some(c1_in_w),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: StreamID {
                id: 5,
                compute_type: ComputeType::PMU,
            },
            targets: target_at(0, gpid(7, ComputeType::PMU, 0)),
            pmu1: Some(passthrough_out(0)),
            mu1: None,
            mu2: None,
            mu3: None,
            cu1: Some(Cu::UnaryMap(elasticy::configs::UnaryMapConfig {
                opc: Opcode::SquareBf16,
                input_idx: 0,
                output_idx: 0,
            })),
            placement: Some(c2_in_n),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::EgressForwarder(EgressForwarderConfig {
            id: StreamID {
                id: 6,
                compute_type: ComputeType::PMU,
            },
            targets: eg_targets1(gpid(8, ComputeType::PMU, 0), c3_in_n),
            forward_target: [None; NUM_PORTS],
            placement: Some(c1_eg_s),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::EgressForwarder(EgressForwarderConfig {
            id: StreamID {
                id: 7,
                compute_type: ComputeType::PMU,
            },
            targets: eg_targets1(gpid(9, ComputeType::PMU, 0), c3_in_w),
            forward_target: [None; NUM_PORTS],
            placement: Some(c2_eg_e),
            order_index: 0,
        }),
        true,
    );
    // Final, same-chip ingress into the accumulator's two ports.
    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: StreamID {
                id: 8,
                compute_type: ComputeType::PMU,
            },
            targets: target_at(1, gpid(10, ComputeType::CU, 1)),
            pmu1: Some(passthrough_out(1)),
            mu1: None,
            mu2: None,
            mu3: None,
            cu1: None,
            placement: Some(c3_in_n),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: StreamID {
                id: 9,
                compute_type: ComputeType::PMU,
            },
            targets: target_at(2, gpid(10, ComputeType::CU, 2)),
            pmu1: Some(passthrough_out(2)),
            mu1: None,
            mu2: None,
            mu3: None,
            cu1: None,
            placement: Some(c3_in_w),
            order_index: 0,
        }),
        true,
    );
    // chip3 convergence: BinaryMap ADD of the two squared partials -> printer.
    sys.dispatch(
        ReconfigurableAnyConfig::ComputeDirect(ComputeDirectConfig {
            id: StreamID {
                id: 10,
                compute_type: ComputeType::CU,
            },
            targets: target_at(0, gpid(11, ComputeType::PMU, 0)),
            cu1: Some(Cu::BinaryMap(BinaryMapConfig {
                opc: Opcode::AddBf16,
                input_idx: [1, 2],
                output_idx: 0,
            })),
            cu2: None,
            mu1: None,
            placement: Some(acc_loc),
            order_index: 0,
        }),
        false,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: StreamID {
                id: 11,
                compute_type: ComputeType::PMU,
            },
            targets: [None; NUM_PORTS],
            pmu1: None,
            mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
            mu2: None,
            mu3: None,
            cu1: None,
            placement: Some(printer_loc),
            order_index: 0,
        }),
        false,
    );

    sys.start();

    let log = printer.printer_log.clone();
    let ok = sim.run_until(12000, || log.borrow().len() >= 32);
    assert!(
        ok,
        "both branches should compute, cross two boundaries each, and converge; got {}",
        log.borrow().len()
    );

    // Both branches stream the identical sequence, each independently
    // squared before crossing, so the converged sum at index i is exactly
    // 2 * (expected_pow2[i])^2 -- any index misalignment between the two
    // branches (e.g. a per-VC delivery reordering bug surviving past the
    // compute stage) would show up as a wrong sum, not just a wrong count.
    let got: Vec<i64> = log
        .borrow()
        .iter()
        .map(|m| match &m.body {
            ChannelMessageBody::Inner((Data::Tile(t), _, _, _)) => t.vals[0],
            other => panic!("expected an Inner Tile message, got {other:?}"),
        })
        .collect();
    let expected: Vec<i64> = expected_pow2(N_DIMS, STRIDE)
        .into_iter()
        .map(|v| 2 * v * v)
        .collect();
    assert_eq!(
        got, expected,
        "converged sum of two independently cross-chip-computed partials must be index-aligned"
    );
}

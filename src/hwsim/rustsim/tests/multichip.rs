//! Native Rust ports of the BSV `multichip-example` programs
//! (`elasticy_synthesis/test/Programs/*MultiChip.bsv`), validating the
//! credit-less cross-chip streaming protocol end-to-end on the
//! [`MultiChipSystem`] harness.
//!
//! Each program lays a source on one chip, a static egress forwarder on that
//! chip's border, a passthrough-bufferize ingress on the neighbour chip's
//! border, and a consumer on the neighbour chip interior — data crosses the
//! credit-less boundary while all handshakes stay on-chip.

use bsv_runtime::Simulation;
use elasticy::configs::{
    ArLinearConfig, BinaryMapConfig, BufferizeConfig, Opcode, PrinterConfig,
    ReconfigurableAnyConfig, ReconfigurableComputeUnitConfig as Cu, ReconfigurableIoUnitConfig,
    ReconfigurableMetaUnitConfig as Mu,
};
use elasticy::groups::{
    ComputeDirect, ComputeDirectConfig, EgressForwarder, EgressForwarderConfig, EgressTarget,
    Io3Meta, Io3MetaConfig, Pmu3MetaCompute, Pmu3MetaComputeConfig,
};
use elasticy::interconnect::{LinkModel, UniformLink};
use elasticy::multichip::MultiChipSystem;
use elasticy::params::NUM_PORTS;
use elasticy::topology::ChipTopology;
use elasticy::types::{
    ChannelMessage, ChannelMessageBody, ComputeType, Data, GlobalPortID, Location, StreamID,
};
use std::rc::Rc;

fn gpid(id: u32, ct: ComputeType, pid: u32) -> GlobalPortID {
    GlobalPortID {
        sid: StreamID {
            id,
            compute_type: ct,
        },
        pid,
    }
}

/// AR_Linear reading `n` dims of extent 2 (=> `2^n` elements), stride `s` each:
/// element value = `s` * (number of index dims currently at 1), emitted in
/// standard binary-counter order (dim 0 = MSB, last active dim = LSB).
fn ar_linear_pow2_scaled(n: usize, s: i64) -> ArLinearConfig {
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

fn ar_linear_pow2(n: usize) -> ArLinearConfig {
    ar_linear_pow2_scaled(n, 8)
}

/// The exact, in-order value sequence `ar_linear_pow2_scaled(5, s)` produces:
/// `s * popcount(i)` for `i` in `0..32`.
fn expected_pow2_5(s: i64) -> Vec<i64> {
    (0u32..32).map(|i| s * i.count_ones() as i64).collect()
}

/// Decode a printer log's `Data::Tile` payloads into their scalar values, in
/// arrival order.
fn log_values(log: &[ChannelMessage]) -> Vec<i64> {
    log.iter()
        .map(|m| match &m.body {
            ChannelMessageBody::Inner((Data::Tile(t), _, _, _)) => t.vals[0],
            other => panic!("expected an Inner Tile message, got {other:?}"),
        })
        .collect()
}

fn bufferize_passthrough() -> BufferizeConfig {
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

fn bufferize_passthrough_out(data_output_idx: usize) -> BufferizeConfig {
    BufferizeConfig {
        data_output_idx,
        ..bufferize_passthrough()
    }
}

fn targets1(t: GlobalPortID) -> [Option<GlobalPortID>; NUM_PORTS] {
    target_at(0, t)
}

fn target_at(port: usize, t: GlobalPortID) -> [Option<GlobalPortID>; NUM_PORTS] {
    let mut a = [None; NUM_PORTS];
    a[port] = Some(t);
    a
}

fn eg_targets1(gpid: GlobalPortID, loc: Location) -> [Option<EgressTarget>; NUM_PORTS] {
    let mut a = [None; NUM_PORTS];
    a[0] = Some(EgressTarget { gpid, loc });
    a
}

#[test]
fn overlap_multichip_streams_all_elements_east_to_west() {
    let mut sim = Simulation::new();
    let topo = ChipTopology::default();
    let sys = MultiChipSystem::build(&mut sim, topo, None);

    // chip 0: source (2,1) -> egress east border (6,4)
    // chip 1: ingress west border (7,3) -> consumer interior (10,2)
    let src_loc = Location { x: 2, y: 1 };
    let egress_loc = Location { x: 6, y: 4 };
    let ingress_loc = Location { x: 7, y: 3 };
    let consumer_loc = Location { x: 10, y: 2 };

    let source = Io3Meta::build(&mut sim);
    let egress = EgressForwarder::build(&mut sim);
    let ingress = Pmu3MetaCompute::build(&mut sim);
    let consumer = Pmu3MetaCompute::build(&mut sim);

    sys.place(
        &mut sim,
        src_loc,
        source.recvs.clone(),
        source.sends.clone(),
        source.id.clone(),
    );
    sys.place_egress(&mut sim, egress_loc, &egress);
    sys.place_ingress(
        &mut sim,
        ingress_loc,
        ingress.recvs.clone(),
        ingress.sends.clone(),
        ingress.id.clone(),
        ingress.targets_handle(),
    );
    sys.place(
        &mut sim,
        consumer_loc,
        consumer.recvs.clone(),
        consumer.sends.clone(),
        consumer.id.clone(),
    );

    {
        let g = source.clone();
        sys.wire_done(&mut sim, ComputeType::IO, src_loc, move || g.is_done());
    }
    {
        let g = egress.clone();
        sys.wire_done(&mut sim, ComputeType::PMU, egress_loc, move || g.is_done());
    }
    {
        let g = ingress.clone();
        sys.wire_done(&mut sim, ComputeType::PMU, ingress_loc, move || g.is_done());
    }
    {
        let g = consumer.clone();
        sys.wire_done(&mut sim, ComputeType::PMU, consumer_loc, move || {
            g.is_done()
        });
    }

    sys.dispatch(
        ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
            id: StreamID {
                id: 0,
                compute_type: ComputeType::IO,
            },
            targets: targets1(gpid(2, ComputeType::PMU, 0)),
            io1: Some(ReconfigurableIoUnitConfig::ArLinear(ar_linear_pow2(5))),
            mu1: None,
            mu2: None,
            mu3: None,
            placement: Some(src_loc),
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
            targets: eg_targets1(gpid(1, ComputeType::PMU, 0), ingress_loc),
            // Onward target carried in the stream header: the ingress forwards to
            // the consumer (gpid 0) at `consumer_loc` without a scheduler round-trip.
            forward_target: eg_targets1(gpid(0, ComputeType::PMU, 0), consumer_loc),
            placement: Some(egress_loc),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: StreamID {
                id: 1,
                compute_type: ComputeType::PMU,
            },
            targets: targets1(gpid(0, ComputeType::PMU, 0)),
            pmu1: Some(bufferize_passthrough()),
            mu1: None,
            mu2: None,
            mu3: None,
            cu1: None,
            placement: Some(ingress_loc),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: StreamID {
                id: 0,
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
        // Not-ready: the ingress's proactive readiness Request promotes it (the
        // header only carries its *location*, not its readiness).
        false,
    );

    sys.start();

    let log = consumer.printer_log.clone();
    let ok = sim.run_until(8000, || log.borrow().len() >= 32);
    assert!(
        ok,
        "consumer should receive all 32 streamed elements; got {}",
        log.borrow().len()
    );
    assert_eq!(
        log_values(&log.borrow()),
        expected_pow2_5(8),
        "exact ordered value sequence, no drops/duplicates/reordering"
    );
}

/// Build and run the vertical (S>N) one-hop chain over `link`, returning the
/// ordered values that reached the consumer within `budget` cycles. Shared by
/// the `VerticalMultiChip` correctness test and the latency-insensitivity test.
fn run_vertical_one_hop(link: Option<Rc<dyn LinkModel>>, budget: u64) -> Vec<i64> {
    let mut sim = Simulation::new();
    let sys = MultiChipSystem::build(&mut sim, ChipTopology::default(), link);

    let src_loc = Location { x: 2, y: 1 }; // chip0
    let egress_loc = Location { x: 4, y: 7 }; // chip0 south border
    let ingress_loc = Location { x: 3, y: 8 }; // chip2 north border
    let consumer_loc = Location { x: 3, y: 10 }; // chip2 interior

    let source = Io3Meta::build(&mut sim);
    let egress = EgressForwarder::build(&mut sim);
    let ingress = Pmu3MetaCompute::build(&mut sim);
    let consumer = Pmu3MetaCompute::build(&mut sim);

    sys.place(
        &mut sim,
        src_loc,
        source.recvs.clone(),
        source.sends.clone(),
        source.id.clone(),
    );
    sys.place_egress(&mut sim, egress_loc, &egress);
    sys.place_ingress(
        &mut sim,
        ingress_loc,
        ingress.recvs.clone(),
        ingress.sends.clone(),
        ingress.id.clone(),
        ingress.targets_handle(),
    );
    sys.place(
        &mut sim,
        consumer_loc,
        consumer.recvs.clone(),
        consumer.sends.clone(),
        consumer.id.clone(),
    );

    sys.dispatch(
        ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
            id: StreamID {
                id: 0,
                compute_type: ComputeType::IO,
            },
            targets: targets1(gpid(0, ComputeType::PMU, 0)),
            io1: Some(ReconfigurableIoUnitConfig::ArLinear(ar_linear_pow2(5))),
            mu1: None,
            mu2: None,
            mu3: None,
            placement: Some(src_loc),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::EgressForwarder(EgressForwarderConfig {
            id: StreamID {
                id: 0,
                compute_type: ComputeType::PMU,
            },
            targets: eg_targets1(gpid(1, ComputeType::PMU, 0), ingress_loc),
            // Header carries the onward hop: ingress forwards to the consumer
            // (gpid 2) at `consumer_loc` with no scheduler request.
            forward_target: eg_targets1(gpid(2, ComputeType::PMU, 0), consumer_loc),
            placement: Some(egress_loc),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: StreamID {
                id: 1,
                compute_type: ComputeType::PMU,
            },
            targets: targets1(gpid(2, ComputeType::PMU, 0)),
            pmu1: Some(bufferize_passthrough()),
            mu1: None,
            mu2: None,
            mu3: None,
            cu1: None,
            placement: Some(ingress_loc),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: StreamID {
                id: 2,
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
        // Not-ready: promoted by the ingress's proactive readiness Request.
        false,
    );

    sys.start();

    let log = consumer.printer_log.clone();
    sim.run_until(budget, || log.borrow().len() >= 32);
    let values = log_values(&log.borrow());
    values
}

/// `VerticalMultiChip`: the vertical (S>N) credit-less link in isolation.
/// chip0 (TL) source -> egress on the south border -> across the y=7/8 boundary
/// -> chip2 (BL) ingress on the north border -> consumer. Mirrors Overlap but
/// crosses the south edge, exercising the vertical data-edge bridge.
#[test]
fn vertical_multichip_streams_all_elements_south_to_north() {
    let got = run_vertical_one_hop(None, 8000);
    assert_eq!(
        got,
        expected_pow2_5(8),
        "exact ordered value sequence over the vertical link, no drops/duplicates/reordering"
    );
}

/// Latency-insensitivity: the exact same vertical chain over a high-latency
/// cross-chip link still delivers all 32 elements, unchanged in count/values —
/// only later. This is the correctness guarantee the credit-less delay-line
/// must preserve as `LinkModel::latency` grows (the M5 property).
#[test]
fn multichip_is_latency_insensitive_over_a_slow_link() {
    let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(UniformLink::with_latency(25)));
    let got = run_vertical_one_hop(link, 20000);
    assert_eq!(
        got,
        expected_pow2_5(8),
        "a 25-cycle boundary link changes timing, not the exact value sequence"
    );
}

/// `DiamondMultiChip`: two IO streams from chip0 fan out over one horizontal and
/// one vertical link, relay through the two off-diagonal chips (each ingress
/// forwarding straight to a local egress), and converge in chip3 (BR) at a
/// BinaryMap ADD whose output is printed. Exercises both link axes plus a
/// two-input on-chip convergence; correctness = 32 elements reach the printer.
#[test]
fn diamond_multichip_converges_both_branches_at_the_accumulate() {
    let mut sim = Simulation::new();
    let sys = MultiChipSystem::build(&mut sim, ChipTopology::default(), None);

    // chip0 (TL)
    let io_a_loc = Location { x: 2, y: 1 };
    let io_b_loc = Location { x: 4, y: 1 };
    let c0_eg_e = Location { x: 6, y: 4 };
    let c0_eg_s = Location { x: 4, y: 7 };
    // chip1 (TR)
    let c1_in_w = Location { x: 7, y: 3 };
    let c1_eg_s = Location { x: 11, y: 7 };
    // chip2 (BL)
    let c2_in_n = Location { x: 3, y: 8 };
    let c2_eg_e = Location { x: 6, y: 12 };
    // chip3 (BR)
    let c3_in_n = Location { x: 10, y: 8 };
    let c3_in_w = Location { x: 7, y: 11 };
    let acc_loc = Location { x: 10, y: 11 };
    let printer_loc = Location { x: 10, y: 10 };

    let io_a = Io3Meta::build(&mut sim);
    let io_b = Io3Meta::build(&mut sim);
    let eg_e = EgressForwarder::build(&mut sim);
    let eg_s = EgressForwarder::build(&mut sim);
    let in_w1 = Pmu3MetaCompute::build(&mut sim);
    let eg_s1 = EgressForwarder::build(&mut sim);
    let in_n2 = Pmu3MetaCompute::build(&mut sim);
    let eg_e2 = EgressForwarder::build(&mut sim);
    let in_n3 = Pmu3MetaCompute::build(&mut sim);
    let in_w3 = Pmu3MetaCompute::build(&mut sim);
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
    sys.place_egress(&mut sim, c0_eg_e, &eg_e);
    sys.place_egress(&mut sim, c0_eg_s, &eg_s);
    sys.place_ingress(
        &mut sim,
        c1_in_w,
        in_w1.recvs.clone(),
        in_w1.sends.clone(),
        in_w1.id.clone(),
        in_w1.targets_handle(),
    );
    sys.place_egress(&mut sim, c1_eg_s, &eg_s1);
    sys.place_ingress(
        &mut sim,
        c2_in_n,
        in_n2.recvs.clone(),
        in_n2.sends.clone(),
        in_n2.id.clone(),
        in_n2.targets_handle(),
    );
    sys.place_egress(&mut sim, c2_eg_e, &eg_e2);
    sys.place_ingress(
        &mut sim,
        c3_in_n,
        in_n3.recvs.clone(),
        in_n3.sends.clone(),
        in_n3.id.clone(),
        in_n3.targets_handle(),
    );
    sys.place_ingress(
        &mut sim,
        c3_in_w,
        in_w3.recvs.clone(),
        in_w3.sends.clone(),
        in_w3.id.clone(),
        in_w3.targets_handle(),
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

    // chip0: two IO sources feeding the two egress tiles.
    let io = |id: u32, target: GlobalPortID, tgt_loc: Location, at: Location| {
        let _ = tgt_loc;
        ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
            id: StreamID {
                id,
                compute_type: ComputeType::IO,
            },
            targets: targets1(target),
            io1: Some(ReconfigurableIoUnitConfig::ArLinear(ar_linear_pow2(5))),
            mu1: None,
            mu2: None,
            mu3: None,
            placement: Some(at),
            order_index: 0,
        })
    };
    sys.dispatch(io(0, gpid(0, ComputeType::PMU, 0), c0_eg_e, io_a_loc), true);
    sys.dispatch(io(1, gpid(1, ComputeType::PMU, 0), c0_eg_s, io_b_loc), true);

    // Static egress forwarders (fixed cross-chip targets). `fwd`/`fwd_loc` is
    // the onward target the *ingress* downstream will forward to, carried in the
    // stream header so that ingress never has to ask the scheduler.
    let eg = |id: u32,
              tgt: GlobalPortID,
              loc: Location,
              at: Location,
              fwd: GlobalPortID,
              fwd_loc: Location| {
        ReconfigurableAnyConfig::EgressForwarder(EgressForwarderConfig {
            id: StreamID {
                id,
                compute_type: ComputeType::PMU,
            },
            targets: eg_targets1(tgt, loc),
            forward_target: eg_targets1(fwd, fwd_loc),
            placement: Some(at),
            order_index: 0,
        })
    };
    // -> chip1 ingress_W, which forwards to chip1 egress_S (gpid 3 @ c1_eg_s).
    sys.dispatch(
        eg(
            0,
            gpid(2, ComputeType::PMU, 0),
            c1_in_w,
            c0_eg_e,
            gpid(3, ComputeType::PMU, 0),
            c1_eg_s,
        ),
        true,
    );
    // -> chip2 ingress_N, which forwards to chip2 egress_E (gpid 5 @ c2_eg_e).
    sys.dispatch(
        eg(
            1,
            gpid(4, ComputeType::PMU, 0),
            c2_in_n,
            c0_eg_s,
            gpid(5, ComputeType::PMU, 0),
            c2_eg_e,
        ),
        true,
    );
    // chip1 egress_S -> chip3 ingress_N, which forwards to accumulate port 1 (gpid 2/CU/1 @ acc_loc).
    sys.dispatch(
        eg(
            3,
            gpid(6, ComputeType::PMU, 0),
            c3_in_n,
            c1_eg_s,
            gpid(2, ComputeType::CU, 1),
            acc_loc,
        ),
        true,
    );
    // chip2 egress_E -> chip3 ingress_W, which forwards to accumulate port 2 (gpid 2/CU/2 @ acc_loc).
    sys.dispatch(
        eg(
            5,
            gpid(7, ComputeType::PMU, 0),
            c3_in_w,
            c2_eg_e,
            gpid(2, ComputeType::CU, 2),
            acc_loc,
        ),
        true,
    );

    // Passthrough ingresses. Relay ingresses forward to a local egress (port 0);
    // the two chip3 ingresses forward to accumulate input ports 1 and 2.
    let ingress = |id: u32, tgt: GlobalPortID, port: usize, at: Location| {
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: StreamID {
                id,
                compute_type: ComputeType::PMU,
            },
            targets: target_at(port, tgt),
            pmu1: Some(bufferize_passthrough_out(port)),
            mu1: None,
            mu2: None,
            mu3: None,
            cu1: None,
            placement: Some(at),
            order_index: 0,
        })
    };
    sys.dispatch(ingress(2, gpid(3, ComputeType::PMU, 0), 0, c1_in_w), true); // -> chip1 egress_S
    sys.dispatch(ingress(4, gpid(5, ComputeType::PMU, 0), 0, c2_in_n), true); // -> chip2 egress_E
    sys.dispatch(ingress(6, gpid(2, ComputeType::CU, 1), 1, c3_in_n), true); // -> accumulate port 1
    sys.dispatch(ingress(7, gpid(2, ComputeType::CU, 2), 2, c3_in_w), true); // -> accumulate port 2

    // chip3 convergence: BinaryMap ADD of ports [1,2] -> port 0 -> printer.
    sys.dispatch(
        ReconfigurableAnyConfig::ComputeDirect(ComputeDirectConfig {
            id: StreamID {
                id: 2,
                compute_type: ComputeType::CU,
            },
            targets: targets1(gpid(8, ComputeType::PMU, 0)),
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
        // Not-ready: promoted by the two cross-chip ingresses' proactive readiness
        // Requests (one per accumulate input port). Its own printer is in turn
        // promoted by the accumulate's ordinary on-chip OutputHandshake Request.
        false,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: StreamID {
                id: 8,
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
    let ok = sim.run_until(8000, || log.borrow().len() >= 32);
    assert!(
        ok,
        "both diamond branches should converge at the ADD and reach the printer; got {}",
        log.borrow().len()
    );
    // io_a and io_b both stream the identical ar_linear_pow2(5) sequence, so
    // the converged ADD output at index i must be exactly 2x that sequence,
    // in order -- any index misalignment between the two branches (e.g. a
    // per-VC delivery reordering bug) would show up as a wrong sum, not just
    // a wrong count.
    assert_eq!(
        log_values(&log.borrow()),
        expected_pow2_5(16),
        "converged ADD output must be index-aligned across both branches"
    );
}

/// `ReconfigMultiChip`: two sequential phases cross the *same* chip0-east ->
/// chip1-west gap, physically reusing the egress and ingress edge tiles. Phase 0
/// streams to printer A; the shared tiles then finish, free, and re-arm (via
/// `order_index`) for phase 1 to a different printer B. Proves the always-active
/// passthrough ingress correctly tears down and re-configures.
#[test]
fn reconfig_multichip_reuses_edge_tiles_across_two_phases() {
    let mut sim = Simulation::new();
    let sys = MultiChipSystem::build(&mut sim, ChipTopology::default(), None);

    let src_loc = Location { x: 2, y: 1 };
    let egress_loc = Location { x: 6, y: 4 };
    let ingress_loc = Location { x: 7, y: 3 };
    let printer_a_loc = Location { x: 10, y: 2 };
    let printer_b_loc = Location { x: 12, y: 2 };

    // The IO source, egress, and ingress tiles are the *same physical groups*
    // reused across both phases; only the printers differ.
    let source = Io3Meta::build(&mut sim);
    let egress = EgressForwarder::build(&mut sim);
    let ingress = Pmu3MetaCompute::build(&mut sim);
    let printer_a = Pmu3MetaCompute::build(&mut sim);
    let printer_b = Pmu3MetaCompute::build(&mut sim);

    sys.place(
        &mut sim,
        src_loc,
        source.recvs.clone(),
        source.sends.clone(),
        source.id.clone(),
    );
    sys.place_egress(&mut sim, egress_loc, &egress);
    sys.place_ingress(
        &mut sim,
        ingress_loc,
        ingress.recvs.clone(),
        ingress.sends.clone(),
        ingress.id.clone(),
        ingress.targets_handle(),
    );
    sys.place(
        &mut sim,
        printer_a_loc,
        printer_a.recvs.clone(),
        printer_a.sends.clone(),
        printer_a.id.clone(),
    );
    sys.place(
        &mut sim,
        printer_b_loc,
        printer_b.recvs.clone(),
        printer_b.sends.clone(),
        printer_b.id.clone(),
    );

    // Free each reused tile once its stream finishes, so the scheduler can
    // re-arm it for the next order_index phase.
    {
        let g = source.clone();
        sys.wire_done(&mut sim, ComputeType::IO, src_loc, move || g.is_done());
    }
    {
        let g = egress.clone();
        sys.wire_done(&mut sim, ComputeType::PMU, egress_loc, move || g.is_done());
    }
    {
        let g = ingress.clone();
        sys.wire_done(&mut sim, ComputeType::PMU, ingress_loc, move || g.is_done());
    }

    // Phase 1 uses a distinct stride (12 vs phase 0's 8) so the value
    // assertions below can actually distinguish "correctly reconfigured to
    // phase 1's own stream" from "phase 0 data leaked into phase 1's tile" --
    // with identical configs in both phases, both printers would look
    // identical either way and the check would be vacuous.
    let io = |id: u32, target: GlobalPortID, order: u8, stride: i64| {
        ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
            id: StreamID {
                id,
                compute_type: ComputeType::IO,
            },
            targets: targets1(target),
            io1: Some(ReconfigurableIoUnitConfig::ArLinear(ar_linear_pow2_scaled(
                5, stride,
            ))),
            mu1: None,
            mu2: None,
            mu3: None,
            placement: Some(src_loc),
            order_index: order,
        })
    };
    let eg = |id: u32, tgt: GlobalPortID, fwd: GlobalPortID, fwd_loc: Location, order: u8| {
        ReconfigurableAnyConfig::EgressForwarder(EgressForwarderConfig {
            id: StreamID {
                id,
                compute_type: ComputeType::PMU,
            },
            targets: eg_targets1(tgt, ingress_loc),
            // Each phase carries its own onward header; the shared cache holds
            // both entries (distinct gpids), so the reused ingress forwards each
            // phase's data to the right printer with no scheduler request.
            forward_target: eg_targets1(fwd, fwd_loc),
            placement: Some(egress_loc),
            order_index: order,
        })
    };
    let ingress_cfg = |id: u32, tgt: GlobalPortID, tgt_loc: Location, order: u8| {
        let _ = tgt_loc;
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: StreamID {
                id,
                compute_type: ComputeType::PMU,
            },
            targets: targets1(tgt),
            pmu1: Some(bufferize_passthrough()),
            mu1: None,
            mu2: None,
            mu3: None,
            cu1: None,
            placement: Some(ingress_loc),
            order_index: order,
        })
    };
    let printer = |id: u32, at: Location, order: u8| {
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: StreamID {
                id,
                compute_type: ComputeType::PMU,
            },
            targets: [None; NUM_PORTS],
            pmu1: None,
            mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
            mu2: None,
            mu3: None,
            cu1: None,
            placement: Some(at),
            order_index: order,
        })
    };

    // Phase 0 (order 0): IO0 -> egress(id0) -> ingress(id1) -> printer_A(id2).
    sys.dispatch(io(0, gpid(0, ComputeType::PMU, 0), 0, 8), true);
    sys.dispatch(
        eg(
            0,
            gpid(1, ComputeType::PMU, 0),
            gpid(2, ComputeType::PMU, 0),
            printer_a_loc,
            0,
        ),
        true,
    );
    sys.dispatch(
        ingress_cfg(1, gpid(2, ComputeType::PMU, 0), printer_a_loc, 0),
        true,
    );
    // Not-ready: promoted by the ingress's proactive readiness Request.
    sys.dispatch(printer(2, printer_a_loc, 0), false);

    // Phase 1 (order 1): IO1 -> egress(id3) -> ingress(id4) -> printer_B(id5),
    // reusing the same egress/ingress/source tiles reconfigured to a new target.
    // Only those *reused* tiles carry order_index 1 (their order level advances
    // when their order-0 config dispatches, gating the phase-1 config until the
    // phase-0 stream frees the tile). printer_B sits on its own fresh tile, so
    // it needs no order gating (order 0): a phase-1-only resource whose order
    // level never leaves 0 would otherwise keep an order-1 config stashed
    // forever. It's dispatched not-ready and simply waits for phase-1 data.
    sys.dispatch(io(1, gpid(3, ComputeType::PMU, 0), 1, 12), true);
    sys.dispatch(
        eg(
            3,
            gpid(4, ComputeType::PMU, 0),
            gpid(5, ComputeType::PMU, 0),
            printer_b_loc,
            1,
        ),
        true,
    );
    sys.dispatch(
        ingress_cfg(4, gpid(5, ComputeType::PMU, 0), printer_b_loc, 1),
        true,
    );
    // Not-ready (see phase-0 printer note above).
    sys.dispatch(printer(5, printer_b_loc, 0), false);

    sys.start();

    let log_a = printer_a.printer_log.clone();
    let log_b = printer_b.printer_log.clone();
    let ok = sim.run_until(20000, || {
        log_a.borrow().len() >= 32 && log_b.borrow().len() >= 32
    });
    assert!(
        ok,
        "both phases should complete on the reused edge tiles; A={} B={}",
        log_a.borrow().len(),
        log_b.borrow().len()
    );
    // Each phase's distinct stride proves the reused tiles were actually torn
    // down and reconfigured for phase 1, not just replaying phase 0's state:
    // a leaked/aliased tile would still pass a count-only check but would
    // fail this value check.
    assert_eq!(
        log_values(&log_a.borrow()),
        expected_pow2_5(8),
        "phase 0 delivered its own (stride-8) value sequence to printer A"
    );
    assert_eq!(
        log_values(&log_b.borrow()),
        expected_pow2_5(12),
        "phase 1 delivered its own (stride-12) value sequence to printer B, proving \
         the reused egress/ingress tiles were correctly reconfigured, not aliased"
    );
}

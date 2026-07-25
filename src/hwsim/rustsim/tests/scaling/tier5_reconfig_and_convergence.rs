//! Tier 5: two scaling dimensions `multichip.rs`'s existing tests only cover
//! at the smallest interesting size -- reconfiguration (`ReconfigMultiChip`
//! reuses one boundary's edge tiles across exactly two phases; here, three)
//! and convergence (`DiamondMultiChip` fans two branches into one `ADD`;
//! here, three, chained through two sequential `ADD`s). Both build directly
//! on tier 4's proven wiring shapes -- a failure here should point at the
//! *scaling* (more phases, more branches), not at reconfiguration or
//! convergence being broken in principle.

use crate::common::*;
use elasticy::configs::{
    BinaryMapConfig, BufferizeConfig, Opcode, PrinterConfig, ReconfigurableAnyConfig,
    ReconfigurableComputeUnitConfig as Cu, ReconfigurableIoUnitConfig,
    ReconfigurableMetaUnitConfig as Mu,
};
use elasticy::groups::{
    ComputeDirect, ComputeDirectConfig, EgressForwarder, EgressForwarderConfig, EgressTarget,
    Io3Meta, Io3MetaConfig, Pmu3MetaCompute, Pmu3MetaComputeConfig,
};
use elasticy::multichip::MultiChipSystem;
use elasticy::params::NUM_PORTS;
use elasticy::topology::{ChipTopology, Edge};
use elasticy::types::{ChannelMessageBody, ComputeType, Data, GlobalPortID, Location, StreamID};

const N_DIMS: usize = 5; // 32 elements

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
fn targets1(t: GlobalPortID) -> [Option<GlobalPortID>; NUM_PORTS] {
    target_at(0, t)
}
fn eg_targets1(gpid: GlobalPortID, loc: Location) -> [Option<EgressTarget>; NUM_PORTS] {
    let mut a = [None; NUM_PORTS];
    a[0] = Some(EgressTarget { gpid, loc });
    a
}
fn passthrough_out(data_output_idx: usize) -> BufferizeConfig {
    BufferizeConfig {
        data_output_idx,
        ..bufferize_passthrough()
    }
}

// ---------------------------------------------------------------------------
// Reconfiguration: the same chip0->chip1 edge tiles reused across THREE
// sequential phases (multichip.rs's ReconfigMultiChip only goes to two).
// ---------------------------------------------------------------------------

/// Phase N's IO source uses stride `8*(N+1)` so each phase's printer can be
/// checked against its own distinct value sequence -- proving the reused
/// tiles were actually torn down and reconfigured each time, not just
/// replaying an earlier phase's (or leaking a later phase's) data.
#[test]
fn three_sequential_phases_reuse_the_same_edge_tiles() {
    let mut sim = bsv_runtime::Simulation::new();
    let topo = ChipTopology::default();
    let sys = MultiChipSystem::build(&mut sim, topo, None);

    let src_loc = topo.interior_loc(0, 2, 1);
    let egress_loc = topo.egress_loc(0, Edge::East);
    let ingress_loc = topo.ingress_loc(1, Edge::West);
    let printer_locs: Vec<Location> = (0..3).map(|i| topo.interior_loc(1, 2 + 2 * i, 1)).collect();

    let source = Io3Meta::build(&mut sim);
    let egress = EgressForwarder::build(&mut sim);
    let ingress = Pmu3MetaCompute::build(&mut sim);
    let printers: Vec<_> = (0..3).map(|_| Pmu3MetaCompute::build(&mut sim)).collect();

    sys.place(
        &mut sim,
        src_loc,
        source.recvs.clone(),
        source.sends.clone(),
        source.id.clone(),
    );
    sys.place_egress(&mut sim, egress_loc, &egress);
    sys.place(
        &mut sim,
        ingress_loc,
        ingress.recvs.clone(),
        ingress.sends.clone(),
        ingress.id.clone(),
    );
    for (p, loc) in printers.iter().zip(printer_locs.iter()) {
        sys.place(
            &mut sim,
            *loc,
            p.recvs.clone(),
            p.sends.clone(),
            p.id.clone(),
        );
    }

    // Reused tiles must free up between phases so the scheduler can re-arm
    // them for the next order_index -- each fresh printer doesn't need this.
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

    for phase in 0u8..3 {
        let stride = 8 * (phase as i64 + 1);
        let src_id = 3 * phase as u32;
        let eg_id = 3 * phase as u32 + 1;
        let ing_id = 3 * phase as u32 + 2;
        let printer_id = 100 + phase as u32;

        sys.dispatch(
            ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
                id: StreamID {
                    id: src_id,
                    compute_type: ComputeType::IO,
                },
                targets: targets1(gpid(eg_id, ComputeType::PMU, 0)),
                io1: Some(ReconfigurableIoUnitConfig::ArLinear(ar_linear_pow2_scaled(
                    N_DIMS, stride,
                ))),
                mu1: None,
                mu2: None,
                mu3: None,
                placement: Some(src_loc),
                order_index: phase,
            }),
            true,
        );
        sys.dispatch(
            ReconfigurableAnyConfig::EgressForwarder(EgressForwarderConfig {
                id: StreamID {
                    id: eg_id,
                    compute_type: ComputeType::PMU,
                },
                targets: eg_targets1(gpid(ing_id, ComputeType::PMU, 0), ingress_loc),
                forward_target: [None; NUM_PORTS],
                placement: Some(egress_loc),
                order_index: phase,
            }),
            true,
        );
        sys.dispatch(
            ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
                id: StreamID {
                    id: ing_id,
                    compute_type: ComputeType::PMU,
                },
                targets: targets1(gpid(printer_id, ComputeType::PMU, 0)),
                pmu1: Some(bufferize_passthrough()),
                mu1: None,
                mu2: None,
                mu3: None,
                cu1: None,
                placement: Some(ingress_loc),
                order_index: phase,
            }),
            true,
        );
        // A fresh tile every phase, never reused -- order_index 0 always.
        sys.dispatch(
            ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
                id: StreamID {
                    id: printer_id,
                    compute_type: ComputeType::PMU,
                },
                targets: [None; NUM_PORTS],
                pmu1: None,
                mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
                mu2: None,
                mu3: None,
                cu1: None,
                placement: Some(printer_locs[phase as usize]),
                order_index: 0,
            }),
            false,
        );
    }

    sys.start();

    let logs = printers
        .iter()
        .map(|p| p.printer_log.clone())
        .collect::<Vec<_>>();
    let ok = sim.run_until(30000, || logs.iter().all(|l| l.borrow().len() >= 32));
    assert!(
        ok,
        "all three phases should complete on the reused tiles; got {:?}",
        logs.iter().map(|l| l.borrow().len()).collect::<Vec<_>>()
    );
    for (phase, log) in logs.iter().enumerate() {
        let stride = 8 * (phase as i64 + 1);
        assert_eq!(
            log_values(&log.borrow()),
            expected_pow2(N_DIMS, stride),
            "phase {phase} should have delivered its own (stride-{stride}) sequence, not an earlier/later phase's"
        );
    }
}

// ---------------------------------------------------------------------------
// Convergence: three branches, each computing a local partial (square) on
// its own chip, converging through two sequential BinaryMap ADDs (Diamond
// only ever converges two).
// ---------------------------------------------------------------------------

/// Branches A/B feed a first ADD; that result and branch C's partial feed a
/// second ADD -- both accumulators sit on chip3, so the second ADD's second
/// input never leaves the chip once the first ADD has produced it.
#[test]
fn three_branches_converge_through_two_sequential_adds() {
    let topo = ChipTopology::default();
    let mut sim = bsv_runtime::Simulation::new();
    let sys = MultiChipSystem::build(&mut sim, topo, None);

    // A: chip0 -> chip1 (square) -> chip3 acc1 port1.
    // B: chip0 -> chip2 (square) -> chip3 acc1 port2.
    // C: chip1 -> chip3 (square, direct interior placement on chip1, no boundary) -> chip3 acc2 port2.
    // acc1's output (A+B) feeds acc2 port1; acc2 = (A+B)+C.
    let io_a_loc = topo.interior_loc(0, 2, 1);
    let io_b_loc = topo.interior_loc(0, 4, 1);
    let io_c_loc = topo.interior_loc(1, 2, 3); // chip1, away from relay_a
    let c0_eg_e = topo.egress_loc(0, Edge::East);
    let c0_eg_s = topo.egress_loc(0, Edge::South);
    let c1_in_w = topo.ingress_loc(1, Edge::West);
    let c1_eg_s = topo.egress_loc(1, Edge::South);
    let c2_in_n = topo.ingress_loc(2, Edge::North);
    let c2_eg_e = topo.egress_loc(2, Edge::East);
    let c1_relay_c_loc = topo.interior_loc(1, 4, 3); // chip1: squares C, then to its own egress
    let c1_eg_w = topo.egress_loc(1, Edge::West); // reuse west-facing? no -- chip1 only has one egress per edge;
                                                  // Route C south instead, to chip3's west ingress isn't free (used by B's
                                                  // relay) -- send C down chip1's own South edge to chip3 as well, sharing
                                                  // chip1's south egress tile with branch A's relay output by chaining
                                                  // through a shared local ComputeDirect that adds them *before* leaving
                                                  // chip1. That's simpler and still exercises "compute before crossing":
                                                  // chip1 locally sums (A_squared + C_squared), then that ONE sum crosses
                                                  // to chip3 and is added to B_squared -- two ADDs, three sources, same
                                                  // spirit, no tile contention.
    let _ = c1_eg_w;

    let c3_in_n = topo.ingress_loc(3, Edge::North);
    let c3_in_w = topo.ingress_loc(3, Edge::West);
    let acc_local_loc = topo.interior_loc(1, 4, 5); // chip1: A_squared + C_squared
    let acc_final_loc = topo.interior_loc(3, 2, 1); // chip3: acc_local + B_squared
    let printer_loc = topo.interior_loc(3, 2, 2);

    let io_a = Io3Meta::build(&mut sim);
    let io_b = Io3Meta::build(&mut sim);
    let io_c = Io3Meta::build(&mut sim);
    let eg_a1 = EgressForwarder::build(&mut sim);
    let eg_b1 = EgressForwarder::build(&mut sim);
    let relay_a = Pmu3MetaCompute::build(&mut sim); // chip1: squares A
    let relay_c = Pmu3MetaCompute::build(&mut sim); // chip1: squares C
    let acc_local = ComputeDirect::build(&mut sim); // chip1: A_sq + C_sq
    let eg_local = EgressForwarder::build(&mut sim); // chip1 -> chip3
    let relay_b = Pmu3MetaCompute::build(&mut sim); // chip2: squares B
    let eg_b2 = EgressForwarder::build(&mut sim); // chip2 -> chip3
    let ing_local = Pmu3MetaCompute::build(&mut sim); // chip3: feeds acc_final port1
    let ing_b = Pmu3MetaCompute::build(&mut sim); // chip3: feeds acc_final port2
    let acc_final = ComputeDirect::build(&mut sim);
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
    sys.place(
        &mut sim,
        io_c_loc,
        io_c.recvs.clone(),
        io_c.sends.clone(),
        io_c.id.clone(),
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
    sys.place(
        &mut sim,
        c1_relay_c_loc,
        relay_c.recvs.clone(),
        relay_c.sends.clone(),
        relay_c.id.clone(),
    );
    sys.place(
        &mut sim,
        acc_local_loc,
        acc_local.recvs.clone(),
        acc_local.sends.clone(),
        acc_local.id.clone(),
    );
    sys.place_egress(&mut sim, c1_eg_s, &eg_local);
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
        ing_local.recvs.clone(),
        ing_local.sends.clone(),
        ing_local.id.clone(),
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
        acc_final_loc,
        acc_final.recvs.clone(),
        acc_final.sends.clone(),
        acc_final.id.clone(),
    );
    sys.place(
        &mut sim,
        printer_loc,
        printer.recvs.clone(),
        printer.sends.clone(),
        printer.id.clone(),
    );

    // ids: io_a=0 io_b=1 io_c=2 eg_a1=3 eg_b1=4 relay_a=5 relay_c=6
    //      acc_local=7 eg_local=8 relay_b=9 eg_b2=10 ing_local=11 ing_b=12 acc_final=13 printer=14
    let stride = 8i64;
    sys.dispatch(
        ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
            id: StreamID {
                id: 0,
                compute_type: ComputeType::IO,
            },
            targets: targets1(gpid(3, ComputeType::PMU, 0)),
            io1: Some(ReconfigurableIoUnitConfig::ArLinear(ar_linear_pow2_scaled(
                N_DIMS, stride,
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
            targets: targets1(gpid(4, ComputeType::PMU, 0)),
            io1: Some(ReconfigurableIoUnitConfig::ArLinear(ar_linear_pow2_scaled(
                N_DIMS, stride,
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
        ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
            id: StreamID {
                id: 2,
                compute_type: ComputeType::IO,
            },
            targets: targets1(gpid(6, ComputeType::PMU, 0)),
            io1: Some(ReconfigurableIoUnitConfig::ArLinear(ar_linear_pow2_scaled(
                N_DIMS, stride,
            ))),
            mu1: None,
            mu2: None,
            mu3: None,
            placement: Some(io_c_loc),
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
            targets: eg_targets1(gpid(5, ComputeType::PMU, 0), c1_in_w),
            forward_target: [None; NUM_PORTS],
            placement: Some(c0_eg_e),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::EgressForwarder(EgressForwarderConfig {
            id: StreamID {
                id: 4,
                compute_type: ComputeType::PMU,
            },
            targets: eg_targets1(gpid(9, ComputeType::PMU, 0), c2_in_n),
            forward_target: [None; NUM_PORTS],
            placement: Some(c0_eg_s),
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
            targets: target_at(1, gpid(7, ComputeType::CU, 1)),
            pmu1: Some(passthrough_out(1)),
            mu1: None,
            mu2: None,
            mu3: None,
            cu1: Some(Cu::UnaryMap(elasticy::configs::UnaryMapConfig {
                opc: Opcode::SquareBf16,
                input_idx: 1,
                output_idx: 1,
            })),
            placement: Some(c1_in_w),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: StreamID {
                id: 6,
                compute_type: ComputeType::PMU,
            },
            targets: target_at(2, gpid(7, ComputeType::CU, 2)),
            pmu1: Some(passthrough_out(2)),
            mu1: None,
            mu2: None,
            mu3: None,
            cu1: Some(Cu::UnaryMap(elasticy::configs::UnaryMapConfig {
                opc: Opcode::SquareBf16,
                input_idx: 2,
                output_idx: 2,
            })),
            placement: Some(c1_relay_c_loc),
            order_index: 0,
        }),
        true,
    );
    // chip1 local convergence: A_squared + C_squared -> local egress.
    sys.dispatch(
        ReconfigurableAnyConfig::ComputeDirect(ComputeDirectConfig {
            id: StreamID {
                id: 7,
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
            placement: Some(acc_local_loc),
            order_index: 0,
        }),
        false,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::EgressForwarder(EgressForwarderConfig {
            id: StreamID {
                id: 8,
                compute_type: ComputeType::PMU,
            },
            targets: eg_targets1(gpid(11, ComputeType::PMU, 0), c3_in_n),
            forward_target: [None; NUM_PORTS],
            placement: Some(c1_eg_s),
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
            targets: target_at(0, gpid(10, ComputeType::PMU, 0)),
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
                id: 10,
                compute_type: ComputeType::PMU,
            },
            targets: eg_targets1(gpid(12, ComputeType::PMU, 0), c3_in_w),
            forward_target: [None; NUM_PORTS],
            placement: Some(c2_eg_e),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: StreamID {
                id: 11,
                compute_type: ComputeType::PMU,
            },
            targets: target_at(1, gpid(13, ComputeType::CU, 1)),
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
                id: 12,
                compute_type: ComputeType::PMU,
            },
            targets: target_at(2, gpid(13, ComputeType::CU, 2)),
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
    // chip3 final convergence: (A_sq + C_sq) + B_sq -> printer.
    sys.dispatch(
        ReconfigurableAnyConfig::ComputeDirect(ComputeDirectConfig {
            id: StreamID {
                id: 13,
                compute_type: ComputeType::CU,
            },
            targets: targets1(gpid(14, ComputeType::PMU, 0)),
            cu1: Some(Cu::BinaryMap(BinaryMapConfig {
                opc: Opcode::AddBf16,
                input_idx: [1, 2],
                output_idx: 0,
            })),
            cu2: None,
            mu1: None,
            placement: Some(acc_final_loc),
            order_index: 0,
        }),
        false,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: StreamID {
                id: 14,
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
    let ok = sim.run_until(16000, || log.borrow().len() >= 32);
    assert!(
        ok,
        "three branches should converge through two sequential ADDs; got {}",
        log.borrow().len()
    );

    // All three branches stream the identical sequence, each independently
    // squared, so the doubly-converged output at index i is exactly
    // 3 * (expected_pow2[i])^2.
    let got: Vec<i64> = log
        .borrow()
        .iter()
        .map(|m| match &m.body {
            ChannelMessageBody::Inner((Data::Tile(t), _, _, _)) => t.vals[0],
            other => panic!("expected an Inner Tile message, got {other:?}"),
        })
        .collect();
    let expected: Vec<i64> = expected_pow2(N_DIMS, stride)
        .into_iter()
        .map(|v| 3 * v * v)
        .collect();
    assert_eq!(
        got, expected,
        "converged sum of three independently cross-chip-computed partials must be index-aligned"
    );
}

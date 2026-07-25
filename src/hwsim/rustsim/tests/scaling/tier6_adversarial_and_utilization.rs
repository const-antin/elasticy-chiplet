//! Tier 6 (hardest): two properties that only matter at scale -- that
//! saturating one boundary link can't leak into an *unrelated* boundary's
//! timing (adversarial isolation), and that the interconnect delivery trace
//! actually moves in the direction cross-chip latency predicts, so it's a
//! trustworthy tool for diagnosing *why* a multichip program is slow, not
//! just *that* it's slow.

use crate::common::*;
use elasticy::configs::{
    PrinterConfig, ReconfigurableAnyConfig, ReconfigurableIoUnitConfig,
    ReconfigurableMetaUnitConfig as Mu,
};
use elasticy::groups::{
    EgressForwarder, EgressForwarderConfig, EgressTarget, Io3Meta, Io3MetaConfig, Pmu3MetaCompute,
    Pmu3MetaComputeConfig,
};
use elasticy::interconnect::{LinkModel, UniformLink};
use elasticy::multichip::MultiChipSystem;
use elasticy::params::NUM_PORTS;
use elasticy::topology::Edge;
use elasticy::trace::Tracer;
use elasticy::types::{ComputeType, GlobalPortID, Location, StreamID};
use std::rc::Rc;

const N_DIMS: usize = 5; // 32 elements
const STRIDE: i64 = 8;

/// A [`LinkModel`] that throttles/delays only the boundary between two
/// specific chips (either direction), leaving every other boundary ideal --
/// the seam for an "adversary saturates one link" test without a
/// [`HierarchicalLink`]-style whole-package classification.
struct SingleLinkThrottle {
    chip_a: usize,
    chip_b: usize,
    latency: u32,
    bandwidth: u32,
}
impl SingleLinkThrottle {
    fn targets(&self, src_chip: usize, dst_chip: usize) -> bool {
        (src_chip == self.chip_a && dst_chip == self.chip_b)
            || (src_chip == self.chip_b && dst_chip == self.chip_a)
    }
}
impl LinkModel for SingleLinkThrottle {
    fn latency(&self, src_chip: usize, dst_chip: usize) -> u32 {
        if self.targets(src_chip, dst_chip) {
            self.latency
        } else {
            0
        }
    }
    fn bandwidth(&self, src_chip: usize, dst_chip: usize) -> u32 {
        if self.targets(src_chip, dst_chip) {
            self.bandwidth
        } else {
            u32::MAX
        }
    }
}

// ---------------------------------------------------------------------------
// Adversarial: saturating one boundary must not delay an unrelated one.
// ---------------------------------------------------------------------------

/// Chain A (chip0->chip1, top row) and chain B (chip2->chip3, second row)
/// share one 2x4 mesh but touch completely disjoint physical nodes. Chain
/// B's boundary is heavily throttled (bandwidth-1, latency-20); chain A's
/// is left ideal. Chain A must deliver at *exactly* the same cycle whether
/// or not the saturated chain B exists in the same simulation -- the
/// engine's own module-order-independence guarantee (`bsv_runtime::sim`)
/// means two chains touching disjoint Fifos/Regs can't observably interact,
/// so any drift here would point at a real cross-talk bug, not noise.
#[test]
fn saturating_one_boundary_does_not_change_an_unrelated_boundarys_delivery_cycle() {
    let baseline_cycle = {
        let chain = build_chain(topo_2x4(), None, 0, &[Edge::East], N_DIMS, STRIDE, &[]);
        let mut sim = chain.sim;
        let ok = sim.run_until(8000, || chain.printer_log.borrow().len() >= 32);
        assert!(
            ok,
            "baseline chain A (alone) should deliver all 32 elements"
        );
        sim.cycle()
    };

    let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(SingleLinkThrottle {
        chip_a: 2,
        chip_b: 3,
        latency: 20,
        bandwidth: 1,
    }));
    let two = build_two_chains(
        topo_2x4(),
        link,
        0,
        &[Edge::East],
        2,
        &[Edge::East],
        N_DIMS,
        STRIDE,
    );
    let mut sim = two.sim;
    // Stop the instant chain A alone finishes -- chain B (the saturated one)
    // may still be well behind, and that's the point: this isolates exactly
    // when A finished, not when both did.
    let ok_a = sim.run_until(8000, || two.printer_log_a.borrow().len() >= 32);
    assert!(
        ok_a,
        "chain A should still deliver all 32 elements even with chain B's boundary saturated"
    );
    assert_eq!(
        sim.cycle(),
        baseline_cycle,
        "chain A's delivery cycle must be unaffected by an unrelated boundary's saturation"
    );
}

// ---------------------------------------------------------------------------
// Utilization: the interconnect delivery trace (`elasticy::trace::Tracer`)
// should reflect the boundary's own throughput, not just correctness.
// ---------------------------------------------------------------------------
//
// `Pmu3MetaCompute::pmu1_readback_utilization()` is the wrong diagnostic for
// this: it's a counter internal to `Pmu`'s own store/readback state machine,
// and a passthrough `BufferizeConfig` (the credit-less cross-chip ingress
// this whole suite uses) bypasses `Pmu::eval()` entirely
// (`elements/memory_unit.rs`'s `if cfg.passthrough { ...; return; }`), so it
// reads a constant zero no matter how starved the boundary actually is. The
// interconnect trace has no such blind spot -- it stamps every delivery
// (data, `Request`/`Response`, everything) regardless of which element ends
// up consuming it.

fn gpid(id: u32, ct: ComputeType, pid: u32) -> GlobalPortID {
    GlobalPortID {
        sid: StreamID {
            id,
            compute_type: ct,
        },
        pid,
    }
}
fn targets1(t: GlobalPortID) -> [Option<GlobalPortID>; NUM_PORTS] {
    let mut a = [None; NUM_PORTS];
    a[0] = Some(t);
    a
}
fn eg_targets1(gpid: GlobalPortID, loc: Location) -> [Option<EgressTarget>; NUM_PORTS] {
    let mut a = [None; NUM_PORTS];
    a[0] = Some(EgressTarget { gpid, loc });
    a
}

/// Builds the minimal chip0->chip1 chain by hand (rather than
/// `common::build_chain`) so the test can wire a [`Tracer`] through
/// [`MultiChipSystem::build_traced`] and know the ingress's exact `Location`
/// to filter deliveries by.
fn run_and_trace_ingress_deliveries(
    link: Option<Rc<dyn LinkModel>>,
    budget: u64,
) -> (bool, Rc<Tracer>, Location) {
    let topo = topo_2x2();
    let mut sim = bsv_runtime::Simulation::new();
    let tracer = Tracer::new();
    let sys = MultiChipSystem::build_traced(&mut sim, topo, link, Some(tracer.clone()));

    let src_loc = topo.interior_loc(0, 2, 1);
    let eg_loc = topo.egress_loc(0, Edge::East);
    let ing_loc = topo.ingress_loc(1, Edge::West);
    let printer_loc = topo.interior_loc(1, 2, 1);

    let source = Io3Meta::build(&mut sim);
    let egress = EgressForwarder::build(&mut sim);
    let ingress = Pmu3MetaCompute::build(&mut sim);
    let printer = Pmu3MetaCompute::build(&mut sim);

    sys.place(
        &mut sim,
        src_loc,
        source.recvs.clone(),
        source.sends.clone(),
        source.id.clone(),
    );
    sys.place_egress(&mut sim, eg_loc, &egress);
    sys.place(
        &mut sim,
        ing_loc,
        ingress.recvs.clone(),
        ingress.sends.clone(),
        ingress.id.clone(),
    );
    sys.place(
        &mut sim,
        printer_loc,
        printer.recvs.clone(),
        printer.sends.clone(),
        printer.id.clone(),
    );

    sys.dispatch(
        ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
            id: StreamID {
                id: 0,
                compute_type: ComputeType::IO,
            },
            targets: targets1(gpid(1, ComputeType::PMU, 0)),
            io1: Some(ReconfigurableIoUnitConfig::ArLinear(ar_linear_pow2_scaled(
                N_DIMS, STRIDE,
            ))),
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
                id: 1,
                compute_type: ComputeType::PMU,
            },
            targets: eg_targets1(gpid(2, ComputeType::PMU, 0), ing_loc),
            forward_target: [None; NUM_PORTS],
            placement: Some(eg_loc),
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
            targets: targets1(gpid(3, ComputeType::PMU, 0)),
            pmu1: Some(bufferize_passthrough()),
            mu1: None,
            mu2: None,
            mu3: None,
            cu1: None,
            placement: Some(ing_loc),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: StreamID {
                id: 3,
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
    let ok = sim.run_until(budget, || log.borrow().len() >= 32);
    (ok, tracer, ing_loc)
}

/// A high-latency boundary should spread the ingress's deliveries out over
/// many more cycles than an ideal link would for the exact same 32 elements
/// -- "elements delivered per cycle at this boundary" is a legitimate
/// utilization metric, and it must actually move in the direction the
/// injected latency predicts, not just stay at some constant baseline.
#[test]
fn delivery_trace_utilization_reflects_cross_chip_latency() {
    let (ok_ideal, tracer_ideal, ing_loc) = run_and_trace_ingress_deliveries(None, 8000);
    assert!(ok_ideal, "ideal-link run should deliver all 32 elements");

    let slow_link: Option<Rc<dyn LinkModel>> = Some(Rc::new(UniformLink::with_latency(200)));
    let (ok_slow, tracer_slow, ing_loc_slow) = run_and_trace_ingress_deliveries(slow_link, 20000);
    assert!(
        ok_slow,
        "high-latency run should still deliver all 32 elements, just later"
    );
    assert_eq!(
        ing_loc, ing_loc_slow,
        "sanity: same ingress location in both runs"
    );

    let span = |tracer: &Tracer| -> u64 {
        let events = tracer.events();
        let cycles: Vec<u64> = events
            .iter()
            .filter(|e| e.to == ing_loc)
            .map(|e| e.cycle)
            .collect();
        assert!(
            cycles.len() >= 32,
            "expected at least 32 deliveries at the ingress; got {}",
            cycles.len()
        );
        cycles.iter().max().unwrap() - cycles.iter().min().unwrap()
    };
    let span_ideal = span(&tracer_ideal);
    let span_slow = span(&tracer_slow);

    // Utilization = elements delivered / cycles spanned doing it -- lower
    // utilization (a wider span for the same 32 elements) is exactly what a
    // 200-cycle boundary latency should produce.
    let utilization_ideal = 32.0 / (span_ideal.max(1) as f64);
    let utilization_slow = 32.0 / (span_slow.max(1) as f64);
    assert!(
        utilization_slow < utilization_ideal,
        "a 200-cycle boundary latency should lower delivery utilization at the ingress \
         (ideal={utilization_ideal:.4} over {span_ideal} cycles, slow={utilization_slow:.4} over {span_slow} cycles)"
    );
}

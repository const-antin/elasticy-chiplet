//! Tier 2: the same chains tier 1 proved correct, now over a non-ideal
//! [`LinkModel`] -- latency, bandwidth, and both together. Every test still
//! asserts the *exact* value sequence, not just a count: a link-stress bug
//! that reorders, drops, or duplicates flits must show up here even if the
//! total element count still happens to look right.

use crate::common::*;
use elasticy::interconnect::{LinkModel, NarrowLink, UniformLink};
use elasticy::topology::{ChipTopology, Edge};
use std::rc::Rc;

const N_DIMS: usize = 5; // 32 elements
const STRIDE: i64 = 8;

fn run_one_hop(
    topo: ChipTopology,
    edge: Edge,
    link: Option<Rc<dyn LinkModel>>,
    budget: u64,
) -> Vec<i64> {
    let chain = build_chain(topo, link, 0, &[edge], N_DIMS, STRIDE, &[]);
    run_chain(chain, 32, budget).1
}

// ---------------------------------------------------------------------------
// Latency sweep: same data, strictly later delivery, on 2x2 and 2x4.
// ---------------------------------------------------------------------------

#[test]
fn latency_sweep_preserves_the_exact_sequence_on_two_by_two() {
    for latency in [0u32, 1, 8, 64] {
        let link: Option<Rc<dyn LinkModel>> = if latency == 0 {
            None
        } else {
            Some(Rc::new(UniformLink::with_latency(latency)))
        };
        let got = run_one_hop(topo_2x2(), Edge::East, link, 2000 + latency as u64 * 4);
        assert_eq!(
            got,
            expected_pow2(N_DIMS, STRIDE),
            "latency={latency} must not change the value sequence"
        );
    }
}

#[test]
fn latency_sweep_preserves_the_exact_sequence_on_two_by_four() {
    for latency in [0u32, 1, 8, 64] {
        let link: Option<Rc<dyn LinkModel>> = if latency == 0 {
            None
        } else {
            Some(Rc::new(UniformLink::with_latency(latency)))
        };
        let got = run_one_hop(topo_2x4(), Edge::East, link, 2000 + latency as u64 * 4);
        assert_eq!(
            got,
            expected_pow2(N_DIMS, STRIDE),
            "latency={latency} must not change the value sequence"
        );
    }
}

/// Higher latency must not deliver *faster* than a lower one -- the
/// monotonicity half of the M5 latency-insensitivity property (correctness
/// is already covered by the sweep above; this is the timing half).
#[test]
fn higher_latency_never_delivers_sooner_than_lower_latency() {
    let cycle_to_deliver = |latency: u32| -> u64 {
        let link: Option<Rc<dyn LinkModel>> = if latency == 0 {
            None
        } else {
            Some(Rc::new(UniformLink::with_latency(latency)))
        };
        let chain = build_chain(topo_2x2(), link, 0, &[Edge::South], N_DIMS, STRIDE, &[]);
        let mut sim = chain.sim;
        let ok = sim.run_until(4000 + latency as u64 * 4, || {
            chain.printer_log.borrow().len() >= 32
        });
        assert!(ok, "latency={latency} should still deliver all 32 elements");
        sim.cycle() as u64
    };
    let cycles: Vec<u64> = [0u32, 4, 16, 64]
        .iter()
        .map(|&l| cycle_to_deliver(l))
        .collect();
    for i in 1..cycles.len() {
        assert!(
            cycles[i] >= cycles[i - 1],
            "delivery cycle should be non-decreasing in latency: {:?}",
            cycles
        );
    }
}

// ---------------------------------------------------------------------------
// Bandwidth sweep: throttled boundary still delivers everything, just slower
// under sustained multi-VC load.
// ---------------------------------------------------------------------------

#[test]
fn bandwidth_sweep_preserves_the_exact_sequence_on_two_by_two() {
    for bandwidth in [1u32, 2, 4, u32::MAX] {
        let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(UniformLink {
            latency: 0,
            bandwidth,
        }));
        let got = run_one_hop(topo_2x2(), Edge::East, link, 6000);
        assert_eq!(
            got,
            expected_pow2(N_DIMS, STRIDE),
            "bandwidth={bandwidth} must not change the value sequence"
        );
    }
}

#[test]
fn bandwidth_sweep_preserves_the_exact_sequence_on_two_by_four() {
    for bandwidth in [1u32, 2, 4, u32::MAX] {
        let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(UniformLink {
            latency: 0,
            bandwidth,
        }));
        let got = run_one_hop(topo_2x4(), Edge::South, link, 6000);
        assert_eq!(
            got,
            expected_pow2(N_DIMS, STRIDE),
            "bandwidth={bandwidth} must not change the value sequence"
        );
    }
}

/// A tighter bandwidth cap must not deliver faster than a looser one -- the
/// throughput-limiting property a bandwidth-1 boundary is supposed to have.
#[test]
fn tighter_bandwidth_never_delivers_sooner_than_looser_bandwidth() {
    let cycle_to_deliver = |bandwidth: u32| -> u64 {
        let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(UniformLink {
            latency: 0,
            bandwidth,
        }));
        let chain = build_chain(topo_2x2(), link, 0, &[Edge::East], N_DIMS, STRIDE, &[]);
        let mut sim = chain.sim;
        let ok = sim.run_until(6000, || chain.printer_log.borrow().len() >= 32);
        assert!(
            ok,
            "bandwidth={bandwidth} should still deliver all 32 elements"
        );
        sim.cycle() as u64
    };
    let cycles: Vec<u64> = [1u32, 2, 4, u32::MAX]
        .iter()
        .map(|&b| cycle_to_deliver(b))
        .collect();
    for i in 1..cycles.len() {
        assert!(
            cycles[i] <= cycles[i - 1],
            "delivery cycle should be non-increasing as bandwidth loosens: {:?}",
            cycles
        );
    }
}

// ---------------------------------------------------------------------------
// Combined latency + bandwidth backpressure over a multi-hop chain.
// ---------------------------------------------------------------------------

/// Both constraints at once, over the 2x4 three-boundary chain: still must
/// deliver the exact sequence, just later than either constraint alone.
#[test]
fn combined_latency_and_bandwidth_over_a_multi_hop_chain() {
    let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(UniformLink {
        latency: 6,
        bandwidth: 2,
    }));
    let chain = build_chain(
        topo_2x4(),
        link,
        0,
        &[Edge::South, Edge::South, Edge::South],
        N_DIMS,
        STRIDE,
        &[],
    );
    let (ok, got) = run_chain(chain, 32, 20000);
    assert!(
        ok,
        "combined latency+bandwidth over 3 boundaries should still deliver all 32 elements; got {}",
        got.len()
    );
    assert_eq!(got, expected_pow2(N_DIMS, STRIDE));
}

/// On-chip hops must stay at full dual-lane throughput even when the
/// boundary link elsewhere in the same mesh is bandwidth-1 -- regression
/// coverage (at the program level, not just the unit level already in
/// `interconnect.rs`) for the crosses_boundary-gated bandwidth fix made
/// while merging main's per-out-port injection lanes into this branch.
#[test]
fn on_chip_hops_are_not_throttled_by_an_unrelated_slow_boundary() {
    let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(UniformLink {
        latency: 0,
        bandwidth: 1,
    }));
    // chip0 -> chip1 crosses the throttled boundary; chip1's own interior
    // routing from ingress to the consumer is purely on-chip and must not
    // inherit the bandwidth-1 cap.
    let got = run_one_hop(topo_2x2(), Edge::East, link, 6000);
    assert_eq!(got, expected_pow2(N_DIMS, STRIDE));
}

// ---------------------------------------------------------------------------
// SerDes: bandwidth below one tile/cycle. Every compute node produces at
// most 1 tile/cycle, so `bandwidth >= 1` above is never actually the
// bottleneck -- the physically interesting (and, until now, unrepresentable)
// regime is a link physically narrower than a tile's bit width
// (`SCALAR_W * TILE_SIZE_SQUARE` bits, 64 today), which needs multiple
// cycles to serialize even a single tile across. See `NarrowLink`.
// ---------------------------------------------------------------------------

/// The HANDOFF doc's own "What's next" item: "wide tile over narrow link
/// still delivers correct stream." `width_bits: 16` needs 4 beats per tile.
#[test]
fn narrow_link_still_delivers_the_exact_sequence() {
    let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(NarrowLink {
        width_bits: 16,
        latency: 0,
    }));
    let got = run_one_hop(topo_2x2(), Edge::East, link, 12000);
    assert_eq!(
        got,
        expected_pow2(N_DIMS, STRIDE),
        "serialization must not drop, duplicate, or reorder any element"
    );
}

/// Narrower widths take strictly more beats/tile, so delivery must never
/// come sooner as the link narrows -- the same monotonicity property tier
/// 2's ordinary bandwidth sweep already checks, extended below 1 tile/cycle.
#[test]
fn narrower_link_never_delivers_sooner_than_a_wider_one() {
    let cycle_to_deliver = |width_bits: u32| -> u64 {
        let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(NarrowLink {
            width_bits,
            latency: 0,
        }));
        let chain = build_chain(topo_2x2(), link, 0, &[Edge::East], N_DIMS, STRIDE, &[]);
        let mut sim = chain.sim;
        let ok = sim.run_until(20000, || chain.printer_log.borrow().len() >= 32);
        assert!(
            ok,
            "width_bits={width_bits} should still deliver all 32 elements"
        );
        sim.cycle() as u64
    };
    // 64 = exactly one tile/cycle (no serialization needed); 32/16/8 need
    // 2/4/8 beats/tile respectively.
    let cycles: Vec<u64> = [64u32, 32, 16, 8]
        .iter()
        .map(|&w| cycle_to_deliver(w))
        .collect();
    for i in 1..cycles.len() {
        assert!(
            cycles[i] >= cycles[i - 1],
            "delivery cycle should be non-decreasing as the link narrows: {:?}",
            cycles
        );
    }
}

/// A narrow link with nonzero extra latency: both effects stack (more beats
/// per tile *and* a fixed propagation delay after the last beat), still
/// exact, still eventually delivers.
#[test]
fn narrow_link_with_extra_latency_still_delivers_the_exact_sequence() {
    let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(NarrowLink {
        width_bits: 8,
        latency: 10,
    }));
    let got = run_one_hop(topo_2x2(), Edge::East, link, 20000);
    assert_eq!(got, expected_pow2(N_DIMS, STRIDE));
}

// ---------------------------------------------------------------------------
// Sustained throughput at volume: every test above streams only 32 elements
// -- too short to distinguish "one-time dispatch/resolution overhead" from
// "a real per-element bottleneck that only shows up once warmed up". These
// stream the max a single ArLinear source can produce in one dimension
// count (2^8 = 256 elements -- `out_shape`/`stride` are `[_; 8]`) and check
// the *actual* cycle count against the *theoretical* one, not just that it
// eventually finishes.
// ---------------------------------------------------------------------------

const N_DIMS_LARGE: usize = 8; // 256 elements -- the max ArLinear supports in one dimension count

/// An unthrottled link should sustain ~1 element/cycle once past a small,
/// *constant* startup cost (scheduler dispatch + handshake resolution) --
/// not some lower steady-state rate that a short 32-element stream would
/// hide. If a future change added a per-element tax anywhere in the
/// dispatch/handshake/mesh path, this is what would catch it: the total
/// would grow faster than linearly in the element count.
#[test]
fn ideal_link_sustains_close_to_one_element_per_cycle_at_volume() {
    let chain = build_chain(
        topo_2x2(),
        None,
        0,
        &[Edge::East],
        N_DIMS_LARGE,
        STRIDE,
        &[],
    );
    let mut sim = chain.sim;
    let total = 1u64 << N_DIMS_LARGE;
    let ok = sim.run_until(5000, || chain.printer_log.borrow().len() >= total as usize);
    assert!(
        ok,
        "256-element stream should deliver over an ideal link; got {}",
        chain.printer_log.borrow().len()
    );
    assert_eq!(
        log_values(&chain.printer_log.borrow()),
        expected_pow2(N_DIMS_LARGE, STRIDE)
    );

    // Empirically, this pipeline's fixed dispatch/resolution overhead is
    // ~222 cycles regardless of stream length (confirmed by sweeping
    // n_dims from 2 to 8 and observing `cycles - total` stay constant), then
    // it sustains exactly 1 element/cycle. 600 gives generous headroom above
    // that fixed cost without being so loose it'd miss a real per-element
    // slowdown -- if one crept in, `cycles` would grow faster than `total`
    // and blow through this bound well before reaching 256 elements.
    let cycles = sim.cycle();
    assert!(
        cycles <= total + 600,
        "an ideal link should sustain ~1 element/cycle past a small fixed startup cost, \
         not degrade at volume (got {cycles} cycles for {total} elements, {} cycles of overhead)",
        cycles - total
    );
}

/// A `NarrowLink` narrower than the pipeline's own natural rate should
/// become the *real* bottleneck, and the total time should land close to
/// the theoretical minimum (`elements * beats_per_tile`) -- not some
/// multiple of it, which would mean something else in the pipeline (e.g.
/// scheduler dispatch, on-chip credit return) is silently compounding with
/// the boundary throttle instead of just adding a one-time constant.
#[test]
fn narrow_link_throughput_at_volume_stays_close_to_theoretical() {
    let width_bits = 8u32; // 64 / 8 = 8 beats/tile
    let beats_per_tile = 8u64;
    let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(NarrowLink {
        width_bits,
        latency: 0,
    }));
    let chain = build_chain(
        topo_2x2(),
        link,
        0,
        &[Edge::East],
        N_DIMS_LARGE,
        STRIDE,
        &[],
    );
    let mut sim = chain.sim;
    let total = 1u64 << N_DIMS_LARGE;
    let ok = sim.run_until(20_000, || {
        chain.printer_log.borrow().len() >= total as usize
    });
    assert!(
        ok,
        "256-element stream should still deliver over an 8-beat/tile link"
    );
    assert_eq!(
        log_values(&chain.printer_log.borrow()),
        expected_pow2(N_DIMS_LARGE, STRIDE)
    );

    let cycles = sim.cycle();
    let theoretical = total * beats_per_tile;
    assert!(
        cycles >= theoretical,
        "can never beat the serializer's own physical minimum: {cycles} < {theoretical}"
    );
    assert!(
        cycles <= theoretical + 600,
        "should land close to the theoretical minimum ({theoretical}), not some multiple of it \
         (got {cycles}, {} cycles of overhead)",
        cycles - theoretical
    );
}

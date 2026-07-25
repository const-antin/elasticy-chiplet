//! Tier 3: a "hierarchy" of chips -- two 2x2 packages side by side (a flat
//! 4x2 chip grid; see `common::topo_hierarchical`) -- first proven to route
//! correctly at all (basic connectivity, ideal link), then with a
//! [`HierarchicalLink`] that charges same-package hops less than
//! cross-package ones. Builds on tier 1 (topology scaling) and tier 2 (link
//! stress); a failure here after those two pass points specifically at the
//! package-boundary classification, not at routing or link-stress handling
//! in general.

use crate::common::*;
use elasticy::interconnect::LinkModel;
use elasticy::topology::Edge;
use std::rc::Rc;

const N_DIMS: usize = 5; // 32 elements
const STRIDE: i64 = 8;

fn ideal_hierarchical() -> HierarchicalLink {
    HierarchicalLink {
        package_width: 2,
        chips_x: 4,
        intra_latency: 0,
        intra_bandwidth: u32::MAX,
        inter_latency: 0,
        inter_bandwidth: u32::MAX,
    }
}

// ---------------------------------------------------------------------------
// Basic connectivity: does the 4x2 hierarchical grid route at all?
// ---------------------------------------------------------------------------

/// chip0 -> chip1, both in package 0 -- no seam crossed yet.
#[test]
fn intra_package_hop_delivers_correctly() {
    let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(ideal_hierarchical()));
    let chain = build_chain(
        topo_hierarchical(),
        link,
        0,
        &[Edge::East],
        N_DIMS,
        STRIDE,
        &[],
    );
    let (ok, got) = run_chain(chain, 32, 8000);
    assert!(
        ok,
        "chip0->chip1 (same package) should deliver all 32 elements; got {}",
        got.len()
    );
    assert_eq!(got, expected_pow2(N_DIMS, STRIDE));
}

/// chip1 -> chip2, crossing the package seam (cx=1 -> cx=2) -- proves the
/// seam hop itself routes correctly before any differentiated cost is added.
#[test]
fn inter_package_hop_delivers_correctly() {
    let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(ideal_hierarchical()));
    let chain = build_chain(
        topo_hierarchical(),
        link,
        1,
        &[Edge::East],
        N_DIMS,
        STRIDE,
        &[],
    );
    let (ok, got) = run_chain(chain, 32, 8000);
    assert!(
        ok,
        "chip1->chip2 (crossing packages) should deliver all 32 elements; got {}",
        got.len()
    );
    assert_eq!(got, expected_pow2(N_DIMS, STRIDE));
}

/// The full row, chip0->chip1->chip2->chip3: one intra-package hop, the
/// cross-package seam, then another intra-package hop, all in one chain.
#[test]
fn full_row_spanning_both_packages_delivers_correctly() {
    let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(ideal_hierarchical()));
    let chain = build_chain(
        topo_hierarchical(),
        link,
        0,
        &[Edge::East, Edge::East, Edge::East],
        N_DIMS,
        STRIDE,
        &[],
    );
    let (ok, got) = run_chain(chain, 32, 12000);
    assert!(
        ok,
        "chip0->chip1->chip2->chip3 should deliver all 32 elements; got {}",
        got.len()
    );
    assert_eq!(got, expected_pow2(N_DIMS, STRIDE));
}

// ---------------------------------------------------------------------------
// Differentiated intra/inter-package latency and bandwidth.
// ---------------------------------------------------------------------------

fn slow_inter_hierarchical() -> HierarchicalLink {
    HierarchicalLink {
        package_width: 2,
        chips_x: 4,
        intra_latency: 0,
        intra_bandwidth: u32::MAX,
        inter_latency: 20,
        inter_bandwidth: 1,
    }
}

/// Same value sequence delivered whether the hop stays within a package or
/// crosses the (slower) seam -- correctness first, timing second.
#[test]
fn differentiated_link_preserves_the_exact_sequence_both_sides_of_the_seam() {
    let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(slow_inter_hierarchical()));
    let chain = build_chain(
        topo_hierarchical(),
        link,
        0,
        &[Edge::East],
        N_DIMS,
        STRIDE,
        &[],
    );
    let (_, intra) = run_chain(chain, 32, 8000);

    let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(slow_inter_hierarchical()));
    let chain = build_chain(
        topo_hierarchical(),
        link,
        1,
        &[Edge::East],
        N_DIMS,
        STRIDE,
        &[],
    );
    let (_, inter) = run_chain(chain, 32, 8000);

    assert_eq!(intra, expected_pow2(N_DIMS, STRIDE));
    assert_eq!(inter, expected_pow2(N_DIMS, STRIDE));
}

/// The whole point of a hierarchy: an intra-package hop must deliver
/// strictly sooner than an equal-length inter-package hop over the same
/// (slow-cross-package) link model.
#[test]
fn intra_package_hop_delivers_sooner_than_inter_package_hop() {
    let deliver_cycle = |start_chip: usize| -> u64 {
        let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(slow_inter_hierarchical()));
        let chain = build_chain(
            topo_hierarchical(),
            link,
            start_chip,
            &[Edge::East],
            N_DIMS,
            STRIDE,
            &[],
        );
        let mut sim = chain.sim;
        let ok = sim.run_until(8000, || chain.printer_log.borrow().len() >= 32);
        assert!(
            ok,
            "start_chip={start_chip} should still deliver all 32 elements"
        );
        sim.cycle() as u64
    };
    let intra_cycle = deliver_cycle(0); // chip0 -> chip1, same package
    let inter_cycle = deliver_cycle(1); // chip1 -> chip2, crosses the seam
    assert!(
        intra_cycle < inter_cycle,
        "intra-package hop (cycle {intra_cycle}) should deliver sooner than the slower inter-package hop (cycle {inter_cycle})"
    );
}

/// A full-row chain mixing both link classes in one path (intra, then the
/// seam, then intra again) still delivers the exact sequence under the
/// differentiated link model, not just under the ideal one.
#[test]
fn mixed_intra_and_inter_hops_in_one_chain_deliver_correctly() {
    let link: Option<Rc<dyn LinkModel>> = Some(Rc::new(slow_inter_hierarchical()));
    let chain = build_chain(
        topo_hierarchical(),
        link,
        0,
        &[Edge::East, Edge::East, Edge::East],
        N_DIMS,
        STRIDE,
        &[],
    );
    let (ok, got) = run_chain(chain, 32, 20000);
    assert!(
        ok,
        "chip0->chip1->chip2->chip3 under a differentiated link should still deliver all 32 elements; got {}",
        got.len()
    );
    assert_eq!(got, expected_pow2(N_DIMS, STRIDE));
}

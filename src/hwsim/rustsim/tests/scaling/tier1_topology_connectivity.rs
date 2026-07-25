//! Tier 1 (easiest): does the credit-less cross-chip protocol scale to more
//! chips than the 2x2 default, with no link stress and no interesting
//! per-chip compute? One streamed value sequence per test, exact value+order
//! assertion (not just a count), over increasingly many boundary hops. If
//! anything in this tier fails, the bug is in topology/routing/credit-less
//! boundary plumbing itself -- nothing here depends on link latency,
//! bandwidth, or program complexity, so there's nothing else to rule out
//! first.

use crate::common::*;
use elasticy::topology::Edge;

const N_DIMS: usize = 5; // 32 elements
const STRIDE: i64 = 8;

/// 2x2, one horizontal hop: chip0 (TL) -> chip1 (TR).
#[test]
fn two_by_two_horizontal_one_hop() {
    let chain = build_chain(topo_2x2(), None, 0, &[Edge::East], N_DIMS, STRIDE, &[]);
    let (ok, got) = run_chain(chain, 32, 8000);
    assert!(
        ok,
        "chip0->chip1 (East) should deliver all 32 elements; got {}",
        got.len()
    );
    assert_eq!(got, expected_pow2(N_DIMS, STRIDE));
}

/// 2x2, one vertical hop: chip0 (TL) -> chip2 (BL).
#[test]
fn two_by_two_vertical_one_hop() {
    let chain = build_chain(topo_2x2(), None, 0, &[Edge::South], N_DIMS, STRIDE, &[]);
    let (ok, got) = run_chain(chain, 32, 8000);
    assert!(
        ok,
        "chip0->chip2 (South) should deliver all 32 elements; got {}",
        got.len()
    );
    assert_eq!(got, expected_pow2(N_DIMS, STRIDE));
}

/// 2x2, two hops through a relay chip: chip0 (TL) -> chip1 (TR) -> chip3 (BR).
/// Same relay-forwarding shape as `multichip.rs`'s Diamond test's individual
/// branches, but as a single chain rather than a fan-in convergence.
#[test]
fn two_by_two_diagonal_two_hops_via_relay() {
    let chain = build_chain(
        topo_2x2(),
        None,
        0,
        &[Edge::East, Edge::South],
        N_DIMS,
        STRIDE,
        &[],
    );
    let (ok, got) = run_chain(chain, 32, 12000);
    assert!(
        ok,
        "chip0->chip1->chip3 should deliver all 32 elements; got {}",
        got.len()
    );
    assert_eq!(got, expected_pow2(N_DIMS, STRIDE));
}

/// 2x4 (8 chips), one horizontal hop within the top row: chip0 -> chip1.
/// Sanity check that widening `chips_y` didn't disturb X-axis routing.
#[test]
fn two_by_four_horizontal_one_hop() {
    let chain = build_chain(topo_2x4(), None, 0, &[Edge::East], N_DIMS, STRIDE, &[]);
    let (ok, got) = run_chain(chain, 32, 8000);
    assert!(
        ok,
        "chip0->chip1 (East) should deliver all 32 elements; got {}",
        got.len()
    );
    assert_eq!(got, expected_pow2(N_DIMS, STRIDE));
}

/// 2x4 (8 chips), a full vertical chain through all three row boundaries:
/// chip0 -> chip2 -> chip4 -> chip6, each relay immediately forwarding south.
/// The main new scaling dimension over the 2x2 tests: three credit-less
/// boundaries and three relay hops in one path, not just one.
#[test]
fn two_by_four_vertical_three_hops_full_column() {
    let chain = build_chain(
        topo_2x4(),
        None,
        0,
        &[Edge::South, Edge::South, Edge::South],
        N_DIMS,
        STRIDE,
        &[],
    );
    let (ok, got) = run_chain(chain, 32, 20000);
    assert!(
        ok,
        "chip0->chip2->chip4->chip6 (3 boundaries) should deliver all 32 elements; got {}",
        got.len()
    );
    assert_eq!(got, expected_pow2(N_DIMS, STRIDE));
}

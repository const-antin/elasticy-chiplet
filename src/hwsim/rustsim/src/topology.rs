//! Multi-chip chiplet topology (`src/System/ModernHeteroSystemImports.bsv` +
//! `src/System/MultiChipSystem.bsv`).
//!
//! A [`ChipTopology`] describes a `chips_x x chips_y` grid of per-chip fabrics
//! laid into one shared absolute coordinate space. Each chip is a
//! `chip_w x chip_h` fabric (`chip_w = 2N+3`, `chip_h = 2N+4` for a per-chip
//! `GRID_N = N`) offset by `(cx*chip_w, cy*chip_h)`.
//!
//! Everything reads its grid extent from the topology, so an arbitrary
//! `chips_x x chips_y` grid (with an arbitrary per-chip `grid_n`) is just a
//! parameter change -- forward-looking toward large chiplet arrays.
//!
//! ## Border ring + edge tiles
//!
//! Each chip fabric has a 1-tile border ring on all four sides holding the
//! cross-chip edge tiles; interior placements are shifted `(+1, +1)`. Per side
//! (N/S/W/E) the ring holds one **ingress** (inner coordinate `N+1`, a
//! passthrough bufferize) and one **egress** (inner coordinate `N+2`, a static
//! forwarder). This mirrors the BSV coordinate functions so ported programs use
//! the same absolute coordinates.
//!
//! ## Credit-less boundary
//!
//! [`ChipTopology::chip_of`] identifies the owning chip of any absolute
//! location. The interconnect ([`crate::interconnect`]) uses this to make every
//! chip-boundary link credit-less: no credit flit ever crosses a boundary,
//! exactly like the BSV `MultiChipSystem` that bridges only the data edges.

use crate::types::Location;

/// The four chip edges. Ingress/egress edge tiles live on the border ring of
/// the side they face.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Edge {
    North,
    South,
    West,
    East,
}

/// A `chips_x x chips_y` grid of per-chip fabrics in one absolute coordinate
/// space. Runtime-parameterized (not compile-time constants) so a testbench can
/// build any chiplet-array size.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ChipTopology {
    /// Per-chip `GRID_N` (interior mesh knob).
    pub grid_n: usize,
    pub chips_x: usize,
    pub chips_y: usize,
}

impl ChipTopology {
    pub fn new(grid_n: usize, chips_x: usize, chips_y: usize) -> Self {
        ChipTopology {
            grid_n,
            chips_x,
            chips_y,
        }
    }

    /// Per-chip fabric width `HETERO_IC_WIDTH = 2N+3`.
    pub fn chip_w(&self) -> usize {
        2 * self.grid_n + 3
    }
    /// Per-chip fabric height `HETERO_IC_HEIGHT = 2N+4`.
    pub fn chip_h(&self) -> usize {
        2 * self.grid_n + 4
    }
    /// Total absolute mesh width `TOTAL_IC_WIDTH = chips_x * chip_w`.
    pub fn total_w(&self) -> usize {
        self.chips_x * self.chip_w()
    }
    /// Total absolute mesh height `TOTAL_IC_HEIGHT = chips_y * chip_h`.
    pub fn total_h(&self) -> usize {
        self.chips_y * self.chip_h()
    }
    pub fn num_chips(&self) -> usize {
        self.chips_x * self.chips_y
    }

    /// Column-major chip index of the chip covering absolute `(x, y)`.
    pub fn chip_of_xy(&self, x: usize, y: usize) -> usize {
        let cx = x / self.chip_w();
        let cy = y / self.chip_h();
        cy * self.chips_x + cx
    }
    pub fn chip_of(&self, loc: Location) -> usize {
        self.chip_of_xy(loc.x as usize, loc.y as usize)
    }

    /// Chip `(cx, cy)` from a flat chip index.
    pub fn chip_xy(&self, chip: usize) -> (usize, usize) {
        (chip % self.chips_x, chip / self.chips_x)
    }

    /// Absolute origin (top-left / scheduler corner) of `chip`.
    pub fn chip_origin(&self, chip: usize) -> Location {
        let (cx, cy) = self.chip_xy(chip);
        Location {
            x: (cx * self.chip_w()) as u32,
            y: (cy * self.chip_h()) as u32,
        }
    }

    /// The scheduler corner (chip-local `(0,0)`) of the chip owning `loc`.
    pub fn sched_corner_of(&self, loc: Location) -> Location {
        self.chip_origin(self.chip_of(loc))
    }

    /// True iff `loc` lies outside `node_chip`'s absolute coordinate window --
    /// the credit-exemption predicate (`mkVCInputUnit`'s `is_off_chip_target`
    /// / `mkVCOutputUnit`'s `off_chip_source`).
    pub fn is_off_chip(&self, node_chip: usize, loc: Location) -> bool {
        self.chip_of(loc) != node_chip
    }

    // ---- Edge-tile placements (mirror ModernHeteroSystemImports.bsv) ----
    //
    // Per side, inner coordinate = N+1 (ingress) / N+2 (egress); the outer
    // coordinate is the border ring: 0 for N/W, `2N+3`/`2N+2` for S/E.

    /// Absolute location of `chip`'s ingress passthrough-bufferize tile on `edge`.
    pub fn ingress_loc(&self, chip: usize, edge: Edge) -> Location {
        self.edge_tile(chip, edge, self.grid_n + 1)
    }
    /// Absolute location of `chip`'s egress forwarder tile on `edge`.
    pub fn egress_loc(&self, chip: usize, edge: Edge) -> Location {
        self.edge_tile(chip, edge, self.grid_n + 2)
    }

    fn edge_tile(&self, chip: usize, edge: Edge, inner: usize) -> Location {
        let o = self.chip_origin(chip);
        let n = self.grid_n;
        let (lx, ly) = match edge {
            Edge::North => (inner, 0),
            Edge::South => (inner, 2 * n + 3),
            Edge::West => (0, inner),
            Edge::East => (2 * n + 2, inner),
        };
        Location {
            x: o.x + lx as u32,
            y: o.y + ly as u32,
        }
    }

    /// An interior placement `(lx, ly)` (chip-local, already border-shifted)
    /// resolved into absolute coordinates on `chip`.
    pub fn interior_loc(&self, chip: usize, lx: usize, ly: usize) -> Location {
        let o = self.chip_origin(chip);
        Location {
            x: o.x + lx as u32,
            y: o.y + ly as u32,
        }
    }
}

impl Default for ChipTopology {
    /// The default matches the BSV `multichip-example` layout: per-chip
    /// `GRID_N = 2` (chip `7x8`) in a `2x2` chiplet grid (total `14x16`).
    fn default() -> Self {
        ChipTopology {
            grid_n: 2,
            chips_x: 2,
            chips_y: 2,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_layout_matches_bsv_multichip_example() {
        let t = ChipTopology::default();
        assert_eq!(t.chip_w(), 7);
        assert_eq!(t.chip_h(), 8);
        assert_eq!(t.total_w(), 14);
        assert_eq!(t.total_h(), 16);
        assert_eq!(t.num_chips(), 4);
    }

    #[test]
    fn chip_of_and_origins() {
        let t = ChipTopology::default();
        // chip 0 (TL) x[0,6] y[0,7]; chip 1 (TR) x[7,13] y[0,7]
        // chip 2 (BL) x[0,6] y[8,15]; chip 3 (BR) x[7,13] y[8,15]
        assert_eq!(t.chip_of(Location { x: 2, y: 1 }), 0);
        assert_eq!(t.chip_of(Location { x: 10, y: 2 }), 1);
        assert_eq!(t.chip_of(Location { x: 3, y: 10 }), 2);
        assert_eq!(t.chip_of(Location { x: 10, y: 10 }), 3);
        assert_eq!(t.chip_origin(1), Location { x: 7, y: 0 });
        assert_eq!(t.chip_origin(2), Location { x: 0, y: 8 });
        assert_eq!(
            t.sched_corner_of(Location { x: 10, y: 2 }),
            Location { x: 7, y: 0 }
        );
    }

    #[test]
    fn edge_tiles_match_bsv_coordinates() {
        let t = ChipTopology::default();
        // n=2: egress E (6,4); ingress W of chip1 -> abs (7,3).
        assert_eq!(t.egress_loc(0, Edge::East), Location { x: 6, y: 4 });
        assert_eq!(t.ingress_loc(1, Edge::West), Location { x: 7, y: 3 });
        // egress S (4,7); ingress N of chip2 -> abs (3,8).
        assert_eq!(t.egress_loc(0, Edge::South), Location { x: 4, y: 7 });
        assert_eq!(t.ingress_loc(2, Edge::North), Location { x: 3, y: 8 });
    }

    #[test]
    fn off_chip_predicate() {
        let t = ChipTopology::default();
        // A flit at chip0 targeting chip1's ingress (7,3) is off-chip.
        assert!(t.is_off_chip(0, Location { x: 7, y: 3 }));
        assert!(!t.is_off_chip(0, Location { x: 6, y: 4 }));
    }
}

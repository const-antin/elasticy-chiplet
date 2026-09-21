use anyhow::{ensure, Result};

#[derive(Clone, Copy, Debug)]
pub struct Geometry {
    pub width: usize,
    pub height: usize,
    pub lanes: usize,
}
impl Geometry {
    pub fn new(grid_n: usize, nx: usize, ny: usize) -> Result<Self> {
        Self::with_mode(grid_n, nx, ny, 0)
    }
    pub fn with_mode(grid_n: usize, nx: usize, ny: usize, mode: u32) -> Result<Self> {
        ensure!(mode <= 1, "unsupported transport mode");
        ensure!((1..=31).contains(&grid_n), "GRID_N must be 1..31");
        let width = 2 * grid_n + 1;
        let height = 2 * grid_n + 2;
        ensure!(
            nx > 0 && ny > 0 && nx <= 64 / width && ny <= 64 / height,
            "mesh exceeds 64x64 hardware coordinates"
        );
        let lanes = 2 * (width + height) * if mode == 1 { 5 } else { 2 };
        ensure!(lanes <= 1024, "geometry exceeds worker lane capacity");
        Ok(Self {
            width,
            height,
            lanes,
        })
    }
    /// Geometry of one node of a design, whose size comes from its tile map
    /// rather than from GRID_N. Nodes of a design differ in size: only the
    /// facing edges of neighbours must agree, which the partition guarantees.
    pub fn of(width: usize, height: usize) -> Result<Self> {
        Self::of_mode(width, height, 0)
    }
    pub fn of_mode(width: usize, height: usize, mode: u32) -> Result<Self> {
        ensure!(mode <= 1, "unsupported transport mode");
        ensure!(
            (1..=64).contains(&width) && (1..=64).contains(&height),
            "node geometry {width}x{height} must fit the 64x64 coordinate space"
        );
        let lanes = 2 * (width + height) * if mode == 1 { 5 } else { 2 };
        ensure!(lanes <= 1024, "geometry exceeds worker lane capacity");
        Ok(Self { width, height, lanes })
    }
    pub fn data_lanes(self) -> usize {
        2 * (self.width + self.height)
    }
    pub fn side_ports(self) -> usize {
        self.width.max(self.height)
    }
    /// Side order N/E/S/W, matching production bandwidth settings.
    pub fn side_port(self, lane: usize) -> (usize, usize) {
        assert!(lane < self.data_lanes());
        if lane < self.height {
            (3, lane)
        } else if lane < 2 * self.height {
            (1, lane - self.height)
        } else if lane < 2 * self.height + self.width {
            (0, lane - 2 * self.height)
        } else {
            (2, lane - 2 * self.height - self.width)
        }
    }
}

/// Directed (source chip, source lane, destination chip, destination lane).
pub fn links(g: Geometry, nx: usize, ny: usize) -> Vec<(usize, usize, usize, usize)> {
    let mut result = Vec::new();
    for y in 0..ny {
        for x in 0..nx {
            let a = y * nx + x;
            for base in (0..g.lanes).step_by(g.data_lanes()) {
                if x + 1 < nx {
                    for p in 0..g.height {
                        result.push((a, base + g.height + p, a + 1, base + p));
                        result.push((a + 1, base + p, a, base + g.height + p));
                    }
                }
                if y + 1 < ny {
                    for p in 0..g.width {
                        result.push((
                            a,
                            base + 2 * g.height + g.width + p,
                            a + nx,
                            base + 2 * g.height + p,
                        ));
                        result.push((
                            a + nx,
                            base + 2 * g.height + p,
                            a,
                            base + 2 * g.height + g.width + p,
                        ));
                    }
                }
            }
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    #[test]
    fn per_node_geometry_accepts_ragged_shapes_and_rejects_impossible_ones() {
        // The default non-chiplet design's four shapes, none of them uniform.
        for (w, h, lanes) in [(3, 3, 24), (2, 3, 20), (3, 2, 20), (2, 2, 16)] {
            let g = Geometry::of(w, h).unwrap();
            assert_eq!((g.width, g.height, g.lanes), (w, h, lanes));
            // Lane numbering must stay inside the side map the node ABI uses.
            for lane in 0..g.data_lanes() {
                let (side, port) = g.side_port(lane);
                assert!(side < 4 && port < g.side_ports());
            }
        }
        assert!(Geometry::of(0, 4).is_err());
        assert!(Geometry::of(4, 65).is_err());
        assert!(Geometry::of_mode(64, 64, 1).is_err());
        assert_eq!(Geometry::of_mode(2, 3, 1).unwrap().lanes, 50);
    }

    #[test]
    fn hybrid_five_planes_keep_the_same_physical_side_mapping() {
        let g = Geometry::with_mode(2, 2, 2, 1).unwrap();
        assert_eq!(g.lanes, 110);
        assert_eq!(g.data_lanes(), 22);
        assert_eq!(g.side_port(21), (2, 4));
        let mesh = links(g, 2, 2);
        assert_eq!(mesh.len(), 220);
        for plane in 0..5 {
            assert!(mesh.contains(&(0, plane*22+6, 1, plane*22)));
            assert!(mesh.contains(&(0, plane*22+17, 2, plane*22+12)));
        }
        assert!(Geometry::with_mode(2, 2, 2, 2).is_err());
    }
    #[test]
    fn geometry_beyond_u64_and_unique_complete_links() {
        for n in [1, 2, 3, 4] {
            let g = Geometry::new(n, 2, 2).unwrap();
            let mesh = links(g, 2, 2);
            assert_eq!(mesh.len(), 2 * g.lanes);
            assert_eq!(
                mesh.iter()
                    .map(|&(a, p, _, _)| (a, p))
                    .collect::<HashSet<_>>()
                    .len(),
                mesh.len()
            );
            assert_eq!(
                mesh.iter()
                    .map(|&(_, _, b, p)| (b, p))
                    .collect::<HashSet<_>>()
                    .len(),
                mesh.len()
            );
            for &(a, p, b, q) in &mesh {
                assert!(mesh.contains(&(b, q, a, p)));
            }
        }
        assert_eq!(Geometry::new(2, 2, 2).unwrap().lanes, 44);
        assert!(Geometry::new(1, 22, 2).is_err());
        assert!(Geometry::new(0, 2, 2).is_err());
    }
    #[test]
    fn single_lane_side_mapping_and_channel_count() {
        let g = Geometry::new(2, 8, 8).unwrap();
        assert_eq!(g.lanes, 44);
        assert_eq!(g.side_ports(), 6);
        assert_eq!(links(g, 8, 8).len(), 2464);
        assert_eq!(g.side_port(0), (3, 0));
        assert_eq!(g.side_port(6), (1, 0));
        assert_eq!(g.side_port(12), (0, 0));
        assert_eq!(g.side_port(17), (2, 0));
        assert_eq!(g.side_port(21), (2, 4));
    }
}

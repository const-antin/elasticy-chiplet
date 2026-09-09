use anyhow::{ensure, Result};

#[derive(Clone, Copy, Debug)]
pub struct Geometry {
    pub width: usize,
    pub height: usize,
    pub lanes: usize,
}
impl Geometry {
    pub fn new(grid_n: usize, nx: usize, ny: usize) -> Result<Self> {
        ensure!((1..=31).contains(&grid_n), "GRID_N must be 1..31");
        let width = 2 * grid_n + 1;
        let height = 2 * grid_n + 2;
        ensure!(
            nx > 0 && ny > 0 && nx <= 64 / width && ny <= 64 / height,
            "mesh exceeds 64x64 hardware coordinates"
        );
        Ok(Self {
            width,
            height,
            lanes: 8 * (width + height),
        })
    }
    pub fn data_lanes(self) -> usize {
        self.lanes / 2
    }
    pub fn side_ports(self) -> usize {
        2 * self.width.max(self.height)
    }
    /// Side order N/E/S/W, matching production bandwidth settings.
    pub fn side_port(self, lane: usize) -> (usize, usize) {
        assert!(lane < self.data_lanes());
        if lane < 2 * self.height {
            (3, lane)
        } else if lane < 4 * self.height {
            (1, lane - 2 * self.height)
        } else if lane < 4 * self.height + 2 * self.width {
            (0, lane - 4 * self.height)
        } else {
            (2, lane - 4 * self.height - 2 * self.width)
        }
    }
}

/// Directed (source chip, source lane, destination chip, destination lane).
pub fn links(g: Geometry, nx: usize, ny: usize) -> Vec<(usize, usize, usize, usize)> {
    let mut result = Vec::new();
    for y in 0..ny {
        for x in 0..nx {
            let a = y * nx + x;
            for base in [0, g.data_lanes()] {
                if x + 1 < nx {
                    for p in 0..2 * g.height {
                        result.push((a, base + 2 * g.height + p, a + 1, base + p));
                        result.push((a + 1, base + p, a, base + 2 * g.height + p));
                    }
                }
                if y + 1 < ny {
                    for p in 0..2 * g.width {
                        result.push((
                            a,
                            base + 4 * g.height + 2 * g.width + p,
                            a + nx,
                            base + 4 * g.height + p,
                        ));
                        result.push((
                            a + nx,
                            base + 4 * g.height + p,
                            a,
                            base + 4 * g.height + 2 * g.width + p,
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
    fn geometry_beyond_u64_and_unique_complete_links() {
        for n in [1, 2, 3] {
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
        assert_eq!(Geometry::new(2, 2, 2).unwrap().lanes, 88);
        assert!(Geometry::new(1, 22, 2).is_err());
        assert!(Geometry::new(0, 2, 2).is_err());
    }
}

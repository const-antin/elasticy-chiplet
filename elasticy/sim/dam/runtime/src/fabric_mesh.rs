use anyhow::{ensure, Result};

/// PMU spill planes after the transport planes: the NoC mesh edge, then the
/// five BFS control channels. Each spans the node's neighbor-grid edge ports.
pub const SPILL_PLANES: usize = 6;

#[derive(Clone, Copy, Debug)]
pub struct Geometry {
    pub width: usize,
    pub height: usize,
    pub lanes: usize,
    /// The node's slice of the PMU neighbor grid; zero when it has no spill lanes.
    pub spill_width: usize,
    pub spill_height: usize,
    /// Cache seam lanes after the spill planes (cache backend only): a fabric
    /// node's request/response pair to the shared L2, or the L2 node's pairs.
    pub cache_lanes: usize,
    pub spill_planes: usize,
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
            nx > 0 && ny > 0 && nx <= 128 / width && ny <= 128 / height,
            "mesh exceeds 128x128 hardware coordinates"
        );
        let lanes = 2 * (width + height) * if mode == 1 { 5 } else { 2 };
        ensure!(lanes <= 1024, "geometry exceeds worker lane capacity");
        Ok(Self {
            width,
            height,
            lanes,
            spill_width: 0,
            spill_height: 0,
            cache_lanes: 0,
            spill_planes: SPILL_PLANES,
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
        Ok(Self { width, height, lanes, spill_width: 0, spill_height: 0, cache_lanes: 0, spill_planes: SPILL_PLANES })
    }
    /// Append spill planes over a neighbor-grid slice (protocol v7), after
    /// the transport planes of either transport. A zero-sized slice leaves
    /// the geometry unchanged.
    pub fn with_spill(self, spill_width: usize, spill_height: usize) -> Result<Self> {
        self.with_spill_planes(spill_width, spill_height, SPILL_PLANES)
    }
    pub fn with_spill_planes(self, spill_width: usize, spill_height: usize, spill_planes: usize) -> Result<Self> {
        ensure!(spill_planes == 6 || spill_planes == 7, "unsupported spill plane count");
        ensure!(
            (spill_width == 0) == (spill_height == 0)
                && spill_width <= 64
                && spill_height <= 64,
            "invalid spill slice {spill_width}x{spill_height}"
        );
        let lanes = self.transport_lanes() + spill_planes * 2 * (spill_width + spill_height) + self.cache_lanes;
        ensure!(lanes <= 1024, "geometry exceeds worker lane capacity");
        Ok(Self { lanes, spill_width, spill_height, spill_planes, ..self })
    }
    /// Append cache seam lanes after every other plane. They carry cache
    /// beats between a fabric node and the shared L2 node, and route by the
    /// design's link list like any other lane.
    pub fn with_cache(self, cache_lanes: usize) -> Result<Self> {
        let lanes = self.lanes - self.cache_lanes + cache_lanes;
        ensure!(lanes <= 1024, "geometry exceeds worker lane capacity");
        Ok(Self { lanes, cache_lanes, ..self })
    }
    /// Data and credit (or hybrid) planes, without spill or cache lanes.
    pub fn transport_lanes(self) -> usize {
        self.lanes - self.spill_planes * self.spill_lanes() - self.cache_lanes
    }
    /// Spill and cache lanes keep legacy semantics under either transport: an
    /// offered flit may be refused and stays queued until acknowledged.
    pub fn is_spill(self, lane: usize) -> bool {
        lane >= self.transport_lanes()
    }
    /// Cache seam lanes, past the spill planes.
    pub fn is_cache(self, lane: usize) -> bool {
        lane >= self.lanes - self.cache_lanes
    }
    /// L pipeline slots allow one injection per hardware cycle at delay L.
    /// Hardware hop-credit windows must separately cover the round trip.
    /// Spill/cache lanes retain their independent legacy capacity.
    pub fn host_channel_depth(self, lane: usize, latency: u32) -> usize {
        assert!(lane < self.lanes && latency > 0);
        let hybrid = self.transport_lanes() == 5 * self.data_lanes();
        if self.is_spill(lane) || !hybrid { 20 } else { latency as usize }
    }

    /// Lanes in one spill plane.
    pub fn spill_lanes(self) -> usize {
        2 * (self.spill_width + self.spill_height)
    }
    /// Plane index: transport planes first, then the spill planes. Cache seam
    /// lanes share one plane of their own; the L2 node has no spill planes, so
    /// its seams must not be numbered relative to them.
    pub fn plane(self, lane: usize) -> usize {
        let transport = self.transport_lanes();
        if self.is_cache(lane) {
            usize::MAX
        } else if lane < transport {
            lane / self.data_lanes()
        } else {
            transport / self.data_lanes() + (lane - transport) / self.spill_lanes()
        }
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
            for base in (0..g.transport_lanes()).step_by(g.data_lanes()) {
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
    fn enlarged_chiplet_grid_uses_seven_bit_global_coordinates() {
        let g = Geometry::with_mode(4, 8, 8, 1).unwrap();
        assert_eq!((g.width, g.height), (9, 10));
        assert!(Geometry::new(7, 8, 8).is_ok());
        assert!(Geometry::new(8, 8, 8).is_err());
    }

    #[test]
    fn spill_planes_follow_transport_planes() {
        let g = Geometry::of(3, 2).unwrap().with_spill(3, 2).unwrap();
        assert_eq!((g.transport_lanes(), g.spill_lanes(), g.lanes), (20, 10, 80));
        assert_eq!((g.plane(9), g.plane(10), g.plane(19)), (0, 1, 1));
        assert_eq!((g.plane(20), g.plane(29), g.plane(30), g.plane(79)), (2, 2, 3, 7));
        assert_eq!(Geometry::of(3, 2).unwrap().with_spill(0, 0).unwrap().lanes, 20);
        assert!(Geometry::of(3, 2).unwrap().with_spill(3, 0).is_err());
        let hybrid = Geometry::of_mode(3, 2, 1).unwrap().with_spill(3, 2).unwrap();
        assert_eq!((hybrid.transport_lanes(), hybrid.lanes), (50, 110));
        assert_eq!((hybrid.plane(49), hybrid.plane(50), hybrid.plane(109)), (4, 5, 10));
        assert!(!hybrid.is_spill(49) && hybrid.is_spill(50));
        assert!(Geometry::of(40, 40).unwrap().with_spill(40, 40).is_err());
    }

    #[test]
    fn independent_ack_plane_preserves_legacy_spill_layout() {
        let legacy = Geometry::of(3, 2).unwrap().with_spill_planes(3, 2, 6).unwrap();
        let split = Geometry::of(3, 2).unwrap().with_spill_planes(3, 2, 7).unwrap();
        assert_eq!((legacy.transport_lanes(), split.transport_lanes()), (20, 20));
        assert_eq!((legacy.lanes, split.lanes), (80, 90));
        for lane in 0..legacy.lanes {
            assert_eq!(legacy.plane(lane), split.plane(lane));
        }
        assert_eq!(split.plane(89), 8);
        assert!(split.with_spill_planes(3, 2, 8).is_err());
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
        assert!(Geometry::new(1, 43, 2).is_err());
        assert!(Geometry::new(0, 2, 2).is_err());
    }
    #[test]
    fn all_transport_planes_have_a_slot_per_pipeline_cycle() {
        let hybrid=Geometry::of_mode(9,10,1).unwrap().with_spill(2,2).unwrap().with_cache(2).unwrap();
        for latency in [1,2,4,8,16] {
            for lane in 0..hybrid.lanes {
                let expected=if hybrid.is_spill(lane) {20}
                    else {latency as usize};
                assert_eq!(hybrid.host_channel_depth(lane,latency),expected);
            }
        }
        let legacy=Geometry::of(9,10).unwrap();
        assert!((0..legacy.lanes).all(|lane|legacy.host_channel_depth(lane,2)==20));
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

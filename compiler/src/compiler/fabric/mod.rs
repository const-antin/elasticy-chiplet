//! CGRA fabric definitions and utilities.

pub mod io;

use std::collections::HashMap;
use std::fmt;
use std::path::PathBuf;

use serde::{Deserialize, Serialize};

use crate::compiler::graph::nodetype::NodeType;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum TileType {
    IO,
    PMU,
    MU,
    CU,
    #[serde(alias = "COMM")]
    Collective,
    MMU,
    // Accept short codes when loading fabric JSON files (see designs/).
    // Canonical (serialised) form stays "Reserved" for backwards compatibility.
    #[serde(alias = "Rsv", alias = "--")]
    Reserved,
}

impl TileType {
    pub fn short_name(&self) -> &'static str {
        match self {
            TileType::IO => "IO",
            TileType::PMU => "PM",
            TileType::MU => "MU",
            TileType::CU => "CU",
            TileType::Collective => "PSG",
            TileType::MMU => "MM",
            TileType::Reserved => "--",
        }
    }
}

impl fmt::Display for TileType {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.short_name())
    }
}

/// Map from packing NodeType to placement TileType.
pub fn node_type_to_tile_type(nts: &[NodeType]) -> TileType {
    if nts.contains(&NodeType::Collective) {
        TileType::Collective
    } else if nts.iter().any(|n| matches!(n, NodeType::IO)) {
        TileType::IO
    } else if nts.iter().any(|n| matches!(n, NodeType::Matmul)) {
        TileType::MMU
    } else if nts.iter().any(|n| matches!(n, NodeType::PMU)) {
        TileType::PMU
    } else if nts.iter().any(|n| matches!(n, NodeType::ElementWise)) {
        TileType::CU
    } else {
        TileType::PMU
    }
}

/// A CGRA fabric: a 2D grid where each cell is independently typed.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct CgraFabric {
    pub grid: Vec<Vec<TileType>>,
    #[serde(default)]
    pub chiplets: Option<ChipletTopology>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ChipletTopology {
    pub grid_x: usize,
    pub grid_y: usize,
    pub local_width: usize,
    pub local_height: usize,
    pub traffic_cost: f64,
    /// Fixed local gateway used by hierarchical package traffic.
    #[serde(default)]
    pub comm_offset: Option<(usize, usize)>,
    /// Physical mesh attachment; COMM itself has a separate address.
    #[serde(default)]
    pub gateway_offset: (usize, usize),
    /// Earlier phases fix the logical-to-physical mapping for later phases.
    #[serde(skip)]
    pub bindings: HashMap<crate::compiler::graph::nodes::ChipletPlacement, (usize, usize)>,
}

/// Path of the design this run places onto, if `HWSIM_DESIGN` selects one.
///
/// A design describes one chip as an explicit tile map (see `designs/README.md`).
/// The DAM backend may simulate it with several node processes, but those seams
/// are cuts through on-chip wiring, so placement treats the fabric as flat.
pub fn design_path() -> Option<PathBuf> {
    std::env::var_os("HWSIM_DESIGN").map(PathBuf::from)
}

pub fn chiplet_mode_enabled() -> bool {
    std::env::var("HWSIM_CHIPLET_MODE").is_ok_and(|v| v == "1")
        || ["HWSIM_CHIPLET_GRID_X", "HWSIM_CHIPLET_GRID_Y", "HWSIM_CHIPLET_GRID_N"]
            .iter().any(|key| std::env::var_os(key).is_some())
}

/// Hardware-compatible repeating (2N+1) × (2N+2) local fabric.
pub fn chiplet_fabric(grid_x: usize, grid_y: usize, n: usize, traffic_cost: f64) -> CgraFabric {
    assert!(grid_x > 0 && grid_y > 0 && n > 0, "chiplet dimensions must be positive");
    assert!(traffic_cost.is_finite() && traffic_cost >= 0.0, "interchip traffic cost must be finite and nonnegative");
    use TileType::*;
    let hierarchical = std::env::var("HWSIM_HIERARCHICAL").is_ok_and(|v| v == "1");
    let (w, h) = (2 * n + 1, 2 * n + 2);
    let mut local = vec![vec![Reserved; w]; h];
    for i in 0..n {
        local[0][2 * i + 1] = IO;
        local[2 * i + 1][0] = IO;
        local[h - 1][2 * i + 1] = IO;
        for j in 0..n {
            local[2 * j + 1][2 * i + 1] = MMU;
            local[2 * j + 2][2 * i + 2] = CU;
        }
        for j in 0..(2 * n + 1) {
            local[j + 1][2 * i + if j % 2 == 0 { 2 } else { 1 }] = PMU;
        }
    }
    if hierarchical { local[0][0] = Collective; }
    let grid = (0..grid_y * h).map(|r| (0..grid_x * w).map(|c| local[r % h][c % w]).collect()).collect();
    let mut fabric = CgraFabric::new(grid);
    fabric.chiplets = Some(ChipletTopology { grid_x, grid_y, local_width: w, local_height: h,
        comm_offset: hierarchical.then_some((0, 0)), gateway_offset: (0,0),
        traffic_cost, bindings: HashMap::new() });
    fabric
}

impl CgraFabric {
    pub fn new(grid: Vec<Vec<TileType>>) -> Self {
        assert!(!grid.is_empty(), "Fabric must have at least one row");
        let width = grid[0].len();
        assert!(width > 0, "Fabric must have at least one column");
        for (i, row) in grid.iter().enumerate() {
            assert_eq!(row.len(), width, "Row {} has width {} but expected {}", i, row.len(), width);
        }
        Self { grid, chiplets: None }
    }

    /// Standard fabric with repeating column pattern across all rows.
    pub fn uniform(rows: usize, col_pattern: &[TileType]) -> Self {
        Self::new(vec![col_pattern.to_vec(); rows])
    }

    pub fn rows(&self) -> usize {
        self.grid.len()
    }

    /// Chiplet coordinate in (row, column) order, matching tile positions.
    pub fn chiplet_at(&self, pos: (usize, usize)) -> (usize, usize) {
        self.chiplets.as_ref().map_or((0, 0), |t| (pos.0 / t.local_height, pos.1 / t.local_width))
    }

    pub fn cols(&self) -> usize {
        self.grid[0].len()
    }

    pub fn tile_type_at(&self, r: usize, c: usize) -> TileType {
        self.grid[r][c]
    }

    /// All (row, col) positions that match a given tile type.
    pub fn tiles_of_type(&self, ty: TileType) -> Vec<(usize, usize)> {
        let mut out = Vec::new();
        for (r, row) in self.grid.iter().enumerate() {
            for (c, &t) in row.iter().enumerate() {
                if t == ty {
                    out.push((r, c));
                }
            }
        }
        out
    }

    /// Count of tiles per type.
    pub fn type_counts(&self) -> HashMap<TileType, usize> {
        let mut counts = HashMap::new();
        for row in &self.grid {
            for &t in row {
                *counts.entry(t).or_insert(0) += 1;
            }
        }
        counts
    }

    /// Minimum per-chiplet tile count per type across all chiplets, or `None`
    /// in monolithic (non-chiplet) mode.
    pub fn per_chiplet_type_counts(&self) -> Option<HashMap<TileType, usize>> {
        let topo = self.chiplets.as_ref()?;
        let mut per_chip: HashMap<(usize, usize), HashMap<TileType, usize>> = HashMap::new();
        for (r, row) in self.grid.iter().enumerate() {
            for (c, &t) in row.iter().enumerate() {
                let chip = (r / topo.local_height, c / topo.local_width);
                *per_chip.entry(chip).or_default().entry(t).or_insert(0) += 1;
            }
        }
        let mut out: HashMap<TileType, usize> = HashMap::new();
        for ty in [
            TileType::IO,
            TileType::PMU,
            TileType::MU,
            TileType::CU,
            TileType::Collective,
            TileType::MMU,
            TileType::Reserved,
        ] {
            let min_cnt = per_chip
                .values()
                .map(|m| m.get(&ty).copied().unwrap_or(0))
                .min()
                .unwrap_or(0);
            if min_cnt > 0 {
                out.insert(ty, min_cnt);
            }
        }
        Some(out)
    }
}

impl fmt::Display for CgraFabric {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        for row in &self.grid {
            let cells: Vec<&str> = row.iter().map(|t| t.short_name()).collect();
            writeln!(f, "| {} |", cells.join(" | "))?;
        }
        Ok(())
    }
}

/// Standard 10×9 CGRA fabric matching the hardware VC interconnect mesh.
///
/// Loads from `designs/monolithic-n4-4x4.json` by
/// default. Set the **`HWSIM_FABRIC`** environment variable to an
/// absolute path to override (the `pnr` binary's `--fabric <path>` flag
/// just sets this for you). See [`default_fabric_hardcoded`] for the
/// literal Rust grid that the bundled JSON mirrors (used in regression
/// tests).
///
/// Default tile counts: 12 IO, 16 MMU, 36 PMU, 16 CU, 10 Reserved.
pub fn default_fabric() -> CgraFabric {
    if let Some(path) = design_path() {
        assert!(!chiplet_mode_enabled(), "HWSIM_DESIGN and chiplet mode cannot be combined");
        assert!(std::env::var_os("HWSIM_FABRIC").is_none(),
            "HWSIM_DESIGN and HWSIM_FABRIC cannot be combined");
        // Non-chiplet designs leave ChipletTopology as None (flat placement);
        // chiplet designs populate ChipletTopology from `chiplets` (or `partition`).
        return crate::compiler::fabric::io::load_fabric_from_json(&path);
    }
    if chiplet_mode_enabled() {
        assert!(std::env::var_os("HWSIM_FABRIC").is_none(), "HWSIM_FABRIC and chiplet mode cannot be combined");
        let dim = |key: &str, default: usize| std::env::var(key).map_or(default, |v|
            v.parse::<usize>().ok().filter(|&n| n > 0).unwrap_or_else(|| panic!("{key} must be a positive integer")));
        let cost = std::env::var("HWSIM_INTERCHIP_TRAFFIC_COST").map_or(5.0, |v|
            v.parse::<f64>().expect("HWSIM_INTERCHIP_TRAFFIC_COST must be numeric"));
        return chiplet_fabric(dim("HWSIM_CHIPLET_GRID_X", 2), dim("HWSIM_CHIPLET_GRID_Y", 2),
            dim("HWSIM_CHIPLET_GRID_N", 1), cost);
    }
    let path = std::env::var_os("HWSIM_FABRIC")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(crate::compiler::fabric::io::default_fabric_path);
    crate::compiler::fabric::io::load_fabric_from_json(&path)
}

/// Hand-written copy of the default fabric. Kept in lock-step with
/// `designs/monolithic-n4-4x4.json` and used as the regression oracle in
/// `crate::compiler::fabric::io::tests::json_matches_hardcoded_default`.
///
/// ```text
///   x=  0    1    2    3    4    5    6    7    8
/// y=0: Rsv  IO   Rsv  IO   Rsv  IO   Rsv  IO   Rsv    ← top IO edge
/// y=1: IO   MMU  PMU  MMU  PMU  MMU  PMU  MMU  PMU
/// y=2: Rsv  PMU  CU   PMU  CU   PMU  CU   PMU  CU
/// y=3: IO   MMU  PMU  MMU  PMU  MMU  PMU  MMU  PMU
/// y=4: Rsv  PMU  CU   PMU  CU   PMU  CU   PMU  CU
/// y=5: IO   MMU  PMU  MMU  PMU  MMU  PMU  MMU  PMU
/// y=6: Rsv  PMU  CU   PMU  CU   PMU  CU   PMU  CU
/// y=7: IO   MMU  PMU  MMU  PMU  MMU  PMU  MMU  PMU
/// y=8: Rsv  PMU  CU   PMU  CU   PMU  CU   PMU  CU
/// y=9: Rsv  IO   PMU  IO   PMU  IO   PMU  IO   PMU    ← bottom IO edge
/// ```
pub fn default_fabric_hardcoded() -> CgraFabric {
    use TileType::*;
    let sw = Reserved;
    CgraFabric::new(vec![
        vec![sw, IO,  sw,  IO,  sw,  IO,  sw,  IO,  sw ],
        vec![IO, MMU, PMU, MMU, PMU, MMU, PMU, MMU, PMU],
        vec![sw,PMU,  CU, PMU,  CU, PMU,  CU, PMU,  CU ],
        vec![IO, MMU, PMU, MMU, PMU, MMU, PMU, MMU, PMU],
        vec![sw,PMU,  CU, PMU,  CU, PMU,  CU, PMU,  CU ],
        vec![IO, MMU, PMU, MMU, PMU, MMU, PMU, MMU, PMU],
        vec![sw,PMU,  CU, PMU,  CU, PMU,  CU, PMU,  CU ],
        vec![IO, MMU, PMU, MMU, PMU, MMU, PMU, MMU, PMU],
        vec![sw,PMU,  CU, PMU,  CU, PMU,  CU, PMU,  CU ],
        vec![sw, IO,  PMU, IO,  PMU, IO,  PMU, IO,  PMU],
    ])
}

pub fn mini_fabric() -> CgraFabric {
    use TileType::*;
    let sw = Reserved;
    CgraFabric::new(vec![
        vec![sw, IO,  sw,  IO,  sw],
        vec![IO, MMU, PMU, MMU, PMU],
        vec![sw,PMU,  CU, PMU,  CU],
        vec![IO, MMU, PMU, MMU, PMU],
        vec![sw,PMU,  CU, PMU,  CU],
        vec![sw, IO,  PMU, IO,  PMU],
    ])
}

/// Build a fabric dynamically sized to fit the given demand.
///
/// Greedily expands a baseline grid pattern (alternating IO and compute rows)
/// until it has enough tiles of each type to accommodate the demand. Starting
/// with a 4×4 baseline, grows row pairs or columns as needed.
pub fn build_fabric_for_demand(demand: &HashMap<TileType, usize>) -> CgraFabric {
    use TileType::*;
    let sw = Reserved;

    let need = |t: TileType| *demand.get(&t).unwrap_or(&0);

    let fits = |nc: usize, nr: usize| -> bool {
        nc * nr >= need(CU)
            && nc * nr >= need(MMU)
            && nc * (2 * nr + 1) >= need(PMU) + need(MU)
            && 2 * nc + nr >= need(IO)
    };

    let mut n_cols = 4usize;
    let mut n_row_pairs = 4usize;
    while !fits(n_cols, n_row_pairs) {
        if n_row_pairs <= n_cols {
            n_row_pairs += 1;
        } else {
            n_cols += 1;
        }
    }

    let width = 1 + 2 * n_cols;

    let mut top_io = vec![sw; width];
    for c in 0..n_cols {
        top_io[1 + 2 * c] = IO;
    }

    let mut bot_io = vec![sw; width];
    for c in 0..n_cols {
        let base = 1 + 2 * c;
        bot_io[base] = IO;
        bot_io[base + 1] = PMU;
    }

    let mut grid = vec![top_io];
    for _ in 0..n_row_pairs {
        let mut row_a = vec![IO; width];
        for c in 0..n_cols {
            let base = 1 + 2 * c;
            row_a[base] = MMU;
            row_a[base + 1] = PMU;
        }
        let mut row_b = vec![sw; width];
        for c in 0..n_cols {
            let base = 1 + 2 * c;
            row_b[base] = PMU;
            row_b[base + 1] = CU;
        }
        grid.push(row_a);
        grid.push(row_b);
    }
    grid.push(bot_io);

    let fabric = CgraFabric::new(grid);
    let counts = fabric.type_counts();
    println!(
        "Auto-sized fabric: {}x{} — CU={}, MMU={}, PMU={}, MU={}, IO={}",
        fabric.rows(),
        fabric.cols(),
        counts.get(&CU).unwrap_or(&0),
        counts.get(&MMU).unwrap_or(&0),
        counts.get(&PMU).unwrap_or(&0),
        counts.get(&MU).unwrap_or(&0),
        counts.get(&IO).unwrap_or(&0),
    );
    fabric
}

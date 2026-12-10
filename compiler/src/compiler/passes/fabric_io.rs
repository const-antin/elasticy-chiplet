//! Load `CgraFabric` definitions from JSON files.
//!
//! Fabric JSON shape (see `designs/monolithic-n4-4x4.json`):
//! ```json
//! {
//!   "name": "...",
//!   "description": "...",
//!   "grid": [["Rsv", "IO", ...], ...]
//! }
//! ```
//!
//! Cell strings accept short codes (`Rsv`/`--` for `Reserved`) thanks to the
//! `#[serde(alias = ...)]` annotations on [`TileType`].

use std::collections::HashMap;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::compiler::passes::fabric::ChipletTopology;
use crate::compiler::passes::placer::{CgraFabric, TileType};

#[derive(Debug, Deserialize, Serialize)]
struct PartitionSpec {
    col_widths: Vec<usize>,
    row_heights: Vec<usize>,
}

/// In-file representation of a fabric. Only `grid` is required.
#[derive(Debug, Deserialize, Serialize)]
struct FabricFile {
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub mode: Option<String>,
    pub grid: Vec<Vec<TileType>>,
    #[serde(default)]
    pub partition: Option<PartitionSpec>,
    #[serde(default)]
    pub chiplets: Option<PartitionSpec>,
}

/// Load a `CgraFabric` from a JSON file. Panics with a context-rich message
/// when the file cannot be read or parsed.
pub fn load_fabric_from_json(path: &Path) -> CgraFabric {
    let bytes = std::fs::read(path)
        .unwrap_or_else(|e| panic!("read fabric {}: {e}", path.display()));
    let f: FabricFile = serde_json::from_slice(&bytes)
        .unwrap_or_else(|e| panic!("parse fabric {}: {e}", path.display()));
    if !f.name.is_empty() {
        println!("Loaded fabric '{}' from {}", f.name, path.display());
    }
    if !f.description.is_empty() {
        println!("  {}", f.description);
    }
    let mut fabric = CgraFabric::new(f.grid);
    if f.mode.as_deref() == Some("chiplet") {
        if let Some(spec) = f.chiplets.as_ref().or(f.partition.as_ref()) {
            assert!(
                !spec.col_widths.is_empty() && !spec.row_heights.is_empty(),
                "chiplet design {} has empty chiplet dimensions",
                path.display()
            );
            let local_width = spec.col_widths[0];
            let local_height = spec.row_heights[0];
            assert!(
                spec.col_widths.iter().all(|&w| w == local_width)
                    && spec.row_heights.iter().all(|&h| h == local_height),
                "chiplet design {} must have uniform chiplet dimensions for hwsim placement",
                path.display()
            );
            let grid_x = spec.col_widths.len();
            let grid_y = spec.row_heights.len();
            assert_eq!(
                grid_x * local_width,
                fabric.cols(),
                "chiplet design {} width mismatch",
                path.display()
            );
            assert_eq!(
                grid_y * local_height,
                fabric.rows(),
                "chiplet design {} height mismatch",
                path.display()
            );
            let traffic_cost = std::env::var("HWSIM_INTERCHIP_TRAFFIC_COST").map_or(5.0, |v| {
                v.parse::<f64>()
                    .expect("HWSIM_INTERCHIP_TRAFFIC_COST must be numeric")
            });
            let comm_offset = if fabric.tile_type_at(0, 0) == TileType::Collective {
                Some((0, 0))
            } else if fabric.tile_type_at(0, local_width - 1) == TileType::Collective {
                Some((0, local_width - 1))
            } else {
                None
            };
            fabric.chiplets = Some(ChipletTopology {
                grid_x,
                grid_y,
                local_width,
                local_height,
                traffic_cost,
                comm_offset,
                gateway_offset: (0, 0),
                bindings: HashMap::new(),
            });
        }
    }
    fabric
}

/// Path to the default fabric design (`designs/monolithic-n4-4x4.json`).
/// Resolved at compile time via `CARGO_MANIFEST_DIR` so it works regardless of
/// the binary's working dir.
pub fn default_fabric_path() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("designs")
        .join("monolithic-n4-4x4.json")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::passes::placer::default_fabric_hardcoded;

    #[test]
    fn json_matches_hardcoded_default() {
        let loaded = load_fabric_from_json(&default_fabric_path());
        let hardcoded = default_fabric_hardcoded();
        assert_eq!(loaded.rows(), hardcoded.rows(), "row count differs");
        assert_eq!(loaded.cols(), hardcoded.cols(), "col count differs");
        for r in 0..loaded.rows() {
            for c in 0..loaded.cols() {
                assert_eq!(
                    loaded.tile_type_at(r, c),
                    hardcoded.tile_type_at(r, c),
                    "tile at (r={r}, c={c}) differs"
                );
            }
        }
        assert_eq!(loaded.type_counts(), hardcoded.type_counts());
    }

    #[test]
    fn json_roundtrip() {
        let original = default_fabric_hardcoded();
        let json = serde_json::to_string_pretty(&FabricFile {
            name: "rt".into(),
            description: String::new(),
            mode: None,
            grid: original.grid.clone(),
            partition: None,
            chiplets: None,
        })
        .expect("serialize");
        let parsed: FabricFile = serde_json::from_str(&json).expect("parse");
        let rebuilt = CgraFabric::new(parsed.grid);
        assert_eq!(rebuilt.type_counts(), original.type_counts());
    }

    #[test]
    fn accepts_short_and_long_reserved() {
        let json = r#"{"name":"t","grid":[["Rsv","Reserved","--","IO","MMU","PMU","CU","MU"]]}"#;
        let parsed: FabricFile = serde_json::from_str(json).expect("parse");
        assert_eq!(parsed.grid[0][0], TileType::Reserved);
        assert_eq!(parsed.grid[0][1], TileType::Reserved);
        assert_eq!(parsed.grid[0][2], TileType::Reserved);
        assert_eq!(parsed.grid[0][3], TileType::IO);
        assert_eq!(parsed.grid[0][4], TileType::MMU);
        assert_eq!(parsed.grid[0][5], TileType::PMU);
        assert_eq!(parsed.grid[0][6], TileType::CU);
        assert_eq!(parsed.grid[0][7], TileType::MU);
    }

    #[test]
    fn loads_partitioned_chiplet_design_topology() {
        let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("..")
            .join("designs")
            .join("chiplet-2x2-n4-dam2x2.json");
        let loaded = load_fabric_from_json(&path);
        assert_eq!(loaded.rows(), 20);
        assert_eq!(loaded.cols(), 18);
        let topo = loaded.chiplets.as_ref().expect("chiplet topology populated");
        assert_eq!((topo.grid_x, topo.grid_y), (2, 2));
        assert_eq!((topo.local_width, topo.local_height), (9, 10));
        assert_eq!(topo.comm_offset, Some((0, 0)));
        assert_eq!(loaded.chiplet_at((0, 0)), (0, 0));
        assert_eq!(loaded.chiplet_at((9, 8)), (0, 0));
        assert_eq!(loaded.chiplet_at((0, 9)), (0, 1));
        assert_eq!(loaded.chiplet_at((10, 9)), (1, 1));
    }

}

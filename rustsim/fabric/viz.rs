//! DAG manifest builder: turns a program's own config list (the same shape
//! every example already builds, e.g. `packed_configs.rs`'s `instructions()`)
//! into a JSON-serializable node/edge graph for `elasticy/tools/visualize.py`.
//!
//! Unlike the sibling BSV project's visualizer (which regex-parses a
//! `PackedConfigs.bsv` text file to reconstruct this same graph), this needs
//! no parsing: every config here is already a live, strongly-typed Rust
//! struct, so `ReconfigurableAnyConfig` serializes directly via `serde` and
//! carries its own full field dump for free.

use super::configs::{ReconfigurableAnyConfig, SchedulableConfig};
use super::params::NUM_PORTS;
use super::types::{ComputeType, GlobalPortID, Location, OrderIndex};

/// One placed config: identity, placement, and the full structured config
/// (every slot's every field -- no regex needed, `serde` walks the real
/// value).
#[derive(serde::Serialize)]
pub struct DagNode {
    pub name: String,
    pub sid: u32,
    pub ct: ComputeType,
    pub coord: Option<Location>,
    pub order_index: OrderIndex,
    pub ready: bool,
    /// Flattened `(out_pid, target)` pairs from the config's per-port target
    /// array.
    pub targets: Vec<(u32, GlobalPortID)>,
    pub config: ReconfigurableAnyConfig,
}

#[derive(serde::Serialize)]
pub struct DagManifest {
    pub nodes: Vec<DagNode>,
}

/// Every `ReconfigurableAnyConfig` variant carries its own `targets: [Option<GlobalPortID>;
/// NUM_PORTS]` field (used by its `Egress`), but there's no shared trait
/// exposing it uniformly -- match on the variant instead of adding one just
/// for this.
fn flatten_targets(cfg: &ReconfigurableAnyConfig) -> Vec<(u32, GlobalPortID)> {
    let raw: &[Option<GlobalPortID>; NUM_PORTS] = match cfg {
        ReconfigurableAnyConfig::ComputeDirect(c) => &c.targets,
        ReconfigurableAnyConfig::MetaChain3(c) => &c.targets,
        ReconfigurableAnyConfig::Matmul0Pre0Post(c) => &c.targets,
        ReconfigurableAnyConfig::Pmu3MetaCompute(c) => &c.targets,
        ReconfigurableAnyConfig::Io3Meta(c) => &c.targets,
        ReconfigurableAnyConfig::Io3MetaPmu(c) => &c.targets,
        // The egress forwarder's targets carry a physical Location too; expose
        // just the GlobalPortID here.
        ReconfigurableAnyConfig::EgressForwarder(c) => {
            return c
                .targets
                .iter()
                .enumerate()
                .filter_map(|(pid, t)| t.map(|tgt| (pid as u32, tgt.gpid)))
                .collect();
        }
    };
    raw.iter()
        .enumerate()
        .filter_map(|(pid, t)| t.map(|gid| (pid as u32, gid)))
        .collect()
}

/// Build a [`DagManifest`] from a program's own `(name, ready, config)` list
/// -- exactly the shape `packed_configs.rs::instructions()` already returns.
pub fn build_dag_manifest(instructions: &[(&str, bool, ReconfigurableAnyConfig)]) -> DagManifest {
    let nodes = instructions
        .iter()
        .map(|(name, ready, cfg)| {
            let sid = cfg.stream_id();
            DagNode {
                name: name.to_string(),
                sid: sid.id,
                ct: sid.compute_type,
                coord: cfg.placement(),
                order_index: cfg.order_index(),
                ready: *ready,
                targets: flatten_targets(cfg),
                config: cfg.clone(),
            }
        })
        .collect();
    DagManifest { nodes }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::elasticy::configs::{
        ArLinearConfig, PrinterConfig, ReconfigurableIoUnitConfig,
        ReconfigurableMetaUnitConfig as Mu,
    };
    use crate::compiler::elasticy::groups::Io3MetaConfig;
    use crate::compiler::elasticy::types::StreamID;

    #[test]
    fn builds_nodes_with_placement_and_flattened_targets() {
        let mut targets = [None; NUM_PORTS];
        targets[2] = Some(GlobalPortID {
            sid: StreamID {
                id: 9,
                compute_type: ComputeType::CU,
            },
            pid: 0,
        });
        let cfg = ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
            id: StreamID {
                id: 0,
                compute_type: ComputeType::IO,
            },
            targets,
            io1: Some(ReconfigurableIoUnitConfig::ArLinear(ArLinearConfig {
                output_idx: 0,
                out_shape: {
                    let mut s = [0u32; 8];
                    s[0] = 2;
                    s
                },
                stride: {
                    let mut s = [0i64; 8];
                    s[0] = 1;
                    s
                },
                ragged: [false; 8],
                ragged_extents: Default::default(),
            })),
            mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
            mu2: None,
            mu3: None,
            placement: Some(Location { x: 5, y: 9 }),
            order_index: 0,
        });

        let manifest = build_dag_manifest(&[("config_0", true, cfg)]);
        assert_eq!(manifest.nodes.len(), 1);
        let node = &manifest.nodes[0];
        assert_eq!(node.name, "config_0");
        assert_eq!(node.sid, 0);
        assert_eq!(node.coord, Some(Location { x: 5, y: 9 }));
        assert!(node.ready);
        assert_eq!(node.targets.len(), 1);
        assert_eq!(node.targets[0].0, 2);
        assert_eq!(node.targets[0].1.sid.id, 9);

        // The full config, including nested slots, must serialize.
        let json = serde_json::to_value(node).unwrap();
        assert!(json["config"]["Io3Meta"]["io1"]["ArLinear"]["out_shape"].is_array());
    }
}

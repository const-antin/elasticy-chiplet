//! `Reconfigurable_META_CHAIN_3` (`src/SCU/Groups/Reconfigurable_META_CHAIN_3.bsv`).
//!
//! 3-stage tile: Meta -> Meta -> Meta. Same `Ingress`/`Egress`-over-FIFO-layers
//! pattern as [`super::super::groups::compute_direct`], just three [`MetaUnit`]s
//! instead of Compute/Compute/Meta. BSV notes this group "isn't currently
//! placed on the fabric" (a design artifact); it's ported here as a second,
//! structurally distinct exercise of the shared group pattern.

use super::super::configs::{
    frag_tags, FragReader, FragWriter, FragmentCodec, ReconfigurableAnyConfig,
    ReconfigurableMetaUnitConfig, SchedulableConfig,
};
use super::super::elements::{MetaUnit, MetaUnitExtra};
use crate::frag_struct;
use super::super::groups::adapters::{Egress, Ingress, Layer};
use super::super::params::{NUM_PORTS, NUM_THREADS};
use super::super::types::{ChannelMessage, ComputeType, GlobalPortID, Location, OrderIndex, StreamID};
use bsv_runtime::Simulation;
use std::cell::RefCell;
use std::rc::{Rc, Weak};

/// 3 pipeline stages -> 4 FIFO layers.
const GROUP_STAGES: usize = 3;

#[derive(Clone, Debug, serde::Serialize)]
pub struct MetaChain3Config {
    pub id: StreamID,
    pub targets: [Option<GlobalPortID>; NUM_PORTS],
    pub mu1: Option<ReconfigurableMetaUnitConfig>,
    pub mu2: Option<ReconfigurableMetaUnitConfig>,
    pub mu3: Option<ReconfigurableMetaUnitConfig>,
    pub placement: Option<Location>,
    pub order_index: OrderIndex,
}

impl SchedulableConfig for MetaChain3Config {
    fn stream_id(&self) -> StreamID {
        self.id
    }
    fn placement(&self) -> Option<Location> {
        self.placement
    }
    fn order_index(&self) -> OrderIndex {
        self.order_index
    }
    fn to_fragments(&self) -> Vec<u16> {
        let mut w = FragWriter::new();
        w.write_u16(frag_tags::META_CHAIN_3);
        self.encode(&mut w);
        w.into_vec()
    }
}
frag_struct!(MetaChain3Config {
    id,
    targets,
    mu1,
    mu2,
    mu3,
    placement,
    order_index
});

pub struct MetaChain3 {
    pub recvs: Layer,
    pub sends: Layer,
    mu1: Rc<MetaUnit>,
    mu2: Rc<MetaUnit>,
    mu3: Rc<MetaUnit>,
    pub id: Rc<RefCell<Option<StreamID>>>,
    targets: Rc<RefCell<[Option<GlobalPortID>; NUM_PORTS]>>,
    pub printer_log: Rc<RefCell<Vec<ChannelMessage>>>,
}

impl MetaChain3 {
    pub fn build(sim: &mut Simulation) -> Rc<MetaChain3> {
        let layers: Vec<Layer> = (0..=GROUP_STAGES)
            .map(|_| {
                (0..NUM_PORTS)
                    .map(|_| sim.fifo::<ChannelMessage>())
                    .collect()
            })
            .collect();
        // Sized to absorb reconvergent-join skew, not the credit window --
        // see `params::GROUP_SKEW_DEPTH` (the mesh-side ingress is separate).
        let skew = crate::compiler::elasticy::params::group_skew_depth();
        let recvs: Layer = (0..NUM_PORTS)
            .map(|_| sim.fifo_with_capacity::<ChannelMessage>(skew))
            .collect();
        let sends: Layer = (0..NUM_PORTS)
            .map(|_| sim.fifo::<ChannelMessage>())
            .collect();

        let id = Rc::new(RefCell::new(None));
        let targets = Rc::new(RefCell::new([None; NUM_PORTS]));
        let printer_log = Rc::new(RefCell::new(Vec::new()));
        let dummy_id = GlobalPortID {
            sid: StreamID {
                id: 0,
                compute_type: ComputeType::MU,
            },
            pid: 0,
        };

        let mut mk_meta = |inp: Layer, out: Layer| {
            let extra = MetaUnitExtra::new(sim);
            Rc::new(MetaUnit::new(
                sim.reg_bank::<u16, NUM_THREADS>(0),
                sim.reg_bank::<u16, NUM_THREADS>(0),
                sim.reg_bank::<bool, NUM_THREADS>(false),
                sim.reg_bank::<bool, NUM_THREADS>(true),
                extra,
                inp,
                out,
                printer_log.clone(),
                dummy_id,
            ))
        };
        let mu1 = mk_meta(layers[0].clone(), layers[1].clone());
        let mu2 = mk_meta(layers[1].clone(), layers[2].clone());
        let mu3 = mk_meta(layers[2].clone(), layers[3].clone());

        Rc::new_cyclic(|weak: &Weak<MetaChain3>| {
            let weak = weak.clone();
            let apply: Box<dyn Fn(ReconfigurableAnyConfig)> = Box::new(move |any| {
                if let ReconfigurableAnyConfig::MetaChain3(cfg) = any {
                    if let Some(g) = weak.upgrade() {
                        g.set_config(cfg);
                    }
                }
            });
            let ingress = Rc::new(Ingress::new(
                id.clone(),
                recvs.clone(),
                layers[0].clone(),
                apply,
            ));
            let egress = Rc::new(Egress::new(
                id.clone(),
                targets.clone(),
                layers[GROUP_STAGES].clone(),
                sends.clone(),
            ));

            sim.add_module(ingress);
            sim.add_module(mu1.clone());
            sim.add_module(mu2.clone());
            sim.add_module(mu3.clone());
            sim.add_module(egress);

            MetaChain3 {
                recvs,
                sends,
                mu1,
                mu2,
                mu3,
                id,
                targets,
                printer_log,
            }
        })
    }

    pub fn set_config(&self, cfg: MetaChain3Config) {
        *self.id.borrow_mut() = Some(cfg.id);
        *self.targets.borrow_mut() = cfg.targets;
        let gid = GlobalPortID {
            sid: cfg.id,
            pid: 0,
        };
        self.mu1.set_id(gid);
        self.mu1.reconfigure(cfg.mu1);
        self.mu2.set_id(gid);
        self.mu2.reconfigure(cfg.mu2);
        self.mu3.set_id(gid);
        self.mu3.reconfigure(cfg.mu3);
    }

    pub fn is_done(&self) -> bool {
        self.mu1.all_outputs_end_token_dequeued()
            && self.mu2.all_outputs_end_token_dequeued()
            && self.mu3.all_outputs_end_token_dequeued()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::elasticy::configs::{PromoteConfig, ReconfigurableMetaUnitConfig as Mu};
    use crate::compiler::elasticy::types::{ChannelMessageBody, Data, Tile};
    use bsv_runtime::Commit;

    #[test]
    fn three_promotes_chain_to_stop_token_plus_three() {
        let mut sim = Simulation::new();
        let group = MetaChain3::build(&mut sim);
        let sid = StreamID {
            id: 3,
            compute_type: ComputeType::MU,
        };
        group.set_config(MetaChain3Config {
            id: sid,
            targets: [None; NUM_PORTS],
            mu1: Some(Mu::Promote(PromoteConfig {
                input_idx: 0,
                output_idx: 0,
                rank: 1,
            })),
            mu2: Some(Mu::Promote(PromoteConfig {
                input_idx: 0,
                output_idx: 0,
                rank: 1,
            })),
            mu3: Some(Mu::Promote(PromoteConfig {
                input_idx: 0,
                output_idx: 0,
                rank: 1,
            })),
            placement: None,
            order_index: 0,
        });

        let gid = GlobalPortID { sid, pid: 0 };
        group.recvs[0].enq(ChannelMessage::data(
            Data::Tile(Tile::from_scalar(1)),
            1,
            1,
            0,
            gid,
        ));
        group.recvs[0].commit();

        let g = group.clone();
        let ok = sim.run_until(50, || g.is_done());
        assert!(ok, "chain of three Promotes should complete");
    }

    #[test]
    fn flatten_then_reshape_chain_through_a_real_group() {
        let mut sim = Simulation::new();
        let group = MetaChain3::build(&mut sim);
        let sid = StreamID {
            id: 4,
            compute_type: ComputeType::MU,
        };
        group.set_config(MetaChain3Config {
            id: sid,
            targets: [None; NUM_PORTS],
            mu1: Some(Mu::Flatten(crate::compiler::elasticy::configs::FlattenConfig {
                input_idx: 0,
                output_idx: 0,
                rank: 1,
            })),
            mu2: Some(Mu::Reshape(crate::compiler::elasticy::configs::ReshapeConfig {
                input_idx: 0,
                output_idx: 0,
                split_dim: 0,
                chunk_size: 1,
                pad_value: None,
            })),
            mu3: Some(Mu::Printer(crate::compiler::elasticy::configs::PrinterConfig { input_idx: 0 })),
            placement: None,
            order_index: 0,
        });

        let gid = GlobalPortID { sid, pid: 0 };
        group.recvs[0].enq(ChannelMessage::data(
            Data::Tile(Tile::from_scalar(7)),
            1,
            1,
            0,
            gid,
        ));
        group.recvs[0].commit();

        let g = group.clone();
        let ok = sim.run_until(50, || g.is_done());
        assert!(
            ok,
            "Flatten -> Reshape chain should complete through a real 3-stage group"
        );
        let log = group.printer_log.borrow();
        assert_eq!(log.len(), 1, "the single element should reach the printer");
        match &log[0].body {
            ChannelMessageBody::Inner((Data::Tile(t), _, _, _)) => assert_eq!(t.vals[0], 7),
            other => panic!("unexpected: {other:?}"),
        }
    }
}

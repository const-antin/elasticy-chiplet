//! `Reconfigurable_COMPUTE_DIRECT` (`src/SCU/Groups/Reconfigurable_COMPUTE_DIRECT.bsv`).
//!
//! 3-stage tile: Compute -> Compute -> Meta. Composes two `ScalarUnit`s and one
//! `MetaUnit` over a shared pipeline of `NUM_STAGES+1` layers of `NUM_PORTS`
//! FIFOs, using the shared [`super::super::groups::adapters`] ingress (`Tag_Data` ->
//! `Tag_Inner`, plus `intercept_config_port0`) and egress (`Tag_Inner` ->
//! `Tag_Data`, tagged with the per-port target).
//!
//! [`ComputeDirect::set_config`] remains available for direct configuration
//! (what every existing test/example uses); [`ComputeDirect::build`] also
//! wires port 0 to accept scheduler-dispatched `ConfigFragment` bursts (see
//! `adapters` module docs), applying them via the same `set_config`.

use super::super::configs::{
    frag_tags, FragReader, FragWriter, FragmentCodec, ReconfigurableAnyConfig,
    ReconfigurableComputeUnitConfig, ReconfigurableMetaUnitConfig, SchedulableConfig,
};
use super::super::elements::{MetaUnit, MetaUnitExtra, ScalarUnit};
use crate::frag_struct;
use super::super::groups::adapters::{Egress, Ingress, Layer};
use super::super::params::{NUM_PORTS, NUM_THREADS};
use super::super::types::{ChannelMessage, GlobalPortID, Location, OrderIndex, StreamID, Tile};
use bsv_runtime::Simulation;
use std::cell::RefCell;
use std::rc::{Rc, Weak};

/// 3 pipeline stages -> 4 FIFO layers.
const GROUP_STAGES: usize = 3;

#[derive(Clone, Debug, serde::Serialize)]
pub struct ComputeDirectConfig {
    pub id: StreamID,
    pub targets: [Option<GlobalPortID>; NUM_PORTS],
    pub cu1: Option<ReconfigurableComputeUnitConfig>,
    pub cu2: Option<ReconfigurableComputeUnitConfig>,
    pub mu1: Option<ReconfigurableMetaUnitConfig>,
    /// Compiler-assigned grid placement for this slot, used by
    /// [`super::super::scheduler::SchedulerCore`]; `None` when configured directly
    /// (bypassing the scheduler), as the existing tests/examples still do.
    pub placement: Option<Location>,
    /// Ordering-constraint tag (`HasOrderIndex` in BSV); `0` means unordered.
    pub order_index: OrderIndex,
}

impl SchedulableConfig for ComputeDirectConfig {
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
        w.write_u16(frag_tags::COMPUTE_DIRECT);
        self.encode(&mut w);
        w.into_vec()
    }
}
frag_struct!(ComputeDirectConfig {
    id,
    targets,
    cu1,
    cu2,
    mu1,
    placement,
    order_index
});

pub struct ComputeDirect {
    pub recvs: Layer,
    pub sends: Layer,
    cu1: Rc<ScalarUnit>,
    cu2: Rc<ScalarUnit>,
    mu1: Rc<MetaUnit>,
    pub id: Rc<RefCell<Option<StreamID>>>,
    targets: Rc<RefCell<[Option<GlobalPortID>; NUM_PORTS]>>,
    pub printer_log: Rc<RefCell<Vec<ChannelMessage>>>,
}

impl ComputeDirect {
    /// Build the group inside `sim`, registering all of its modules. Port 0
    /// accepts scheduler-dispatched `ConfigFragment` bursts, decoded
    /// directly into a `ComputeDirectConfig` (see `adapters` module docs).
    pub fn build(sim: &mut Simulation) -> Rc<ComputeDirect> {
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
                compute_type: super::super::types::ComputeType::CU,
            },
            pid: 0,
        };
        let cu1 = Rc::new(ScalarUnit::new(
            sim.reg_bank::<Option<Tile>, NUM_THREADS>(None),
            sim.reg_bank::<u8, NUM_THREADS>(0),
            sim.reg_bank::<bool, NUM_THREADS>(true),
            layers[0].clone(),
            layers[1].clone(),
            dummy_id,
        ));
        let cu2 = Rc::new(ScalarUnit::new(
            sim.reg_bank::<Option<Tile>, NUM_THREADS>(None),
            sim.reg_bank::<u8, NUM_THREADS>(0),
            sim.reg_bank::<bool, NUM_THREADS>(true),
            layers[1].clone(),
            layers[2].clone(),
            dummy_id,
        ));
        let mu1_extra = MetaUnitExtra::new(sim);
        let mu1 = Rc::new(MetaUnit::new(
            sim.reg_bank::<u16, NUM_THREADS>(0),
            sim.reg_bank::<u16, NUM_THREADS>(0),
            sim.reg_bank::<bool, NUM_THREADS>(false),
            sim.reg_bank::<bool, NUM_THREADS>(true),
            mu1_extra,
            layers[2].clone(),
            layers[3].clone(),
            printer_log.clone(),
            dummy_id,
        ));

        Rc::new_cyclic(|weak: &Weak<ComputeDirect>| {
            let weak = weak.clone();
            let apply: Box<dyn Fn(ReconfigurableAnyConfig)> = Box::new(move |any| {
                if let ReconfigurableAnyConfig::ComputeDirect(cfg) = any {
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
            sim.add_module(cu1.clone());
            sim.add_module(cu2.clone());
            sim.add_module(mu1.clone());
            sim.add_module(egress);

            ComputeDirect {
                recvs,
                sends,
                cu1,
                cu2,
                mu1,
                id,
                targets,
                printer_log,
            }
        })
    }

    /// Dispatch a configuration to the three stages (mirrors the BSV
    /// `intercept_config_port0` apply step).
    pub fn set_config(&self, cfg: ComputeDirectConfig) {
        *self.id.borrow_mut() = Some(cfg.id);
        *self.targets.borrow_mut() = cfg.targets;
        let gid = GlobalPortID {
            sid: cfg.id,
            pid: 0,
        };
        self.cu1.set_id(gid);
        self.cu1.reconfigure(cfg.cu1);
        self.cu2.set_id(gid);
        self.cu2.reconfigure(cfg.cu2);
        self.mu1.set_id(gid);
        self.mu1.reconfigure(cfg.mu1);
    }

    /// True when all three stages report their end token dequeued.
    pub fn is_done(&self) -> bool {
        self.cu1.all_outputs_end_token_dequeued()
            && self.cu2.all_outputs_end_token_dequeued()
            && self.mu1.all_outputs_end_token_dequeued()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::elasticy::configs::ReconfigurableComputeUnitConfig as Cu;
    use crate::compiler::elasticy::configs::ReconfigurableMetaUnitConfig as Mu;
    use crate::compiler::elasticy::configs::{AccumulateConfig, Opcode, PrinterConfig, UnaryMapConfig};
    use crate::compiler::elasticy::types::{ChannelMessageBody, ComputeType, Data};
    use bsv_runtime::Commit;

    /// End-to-end proof that `intercept_config_port0` (real fragment
    /// reassembly + decode + apply, no registry) produces the same result as
    /// calling `set_config` directly — exercised once here since every group
    /// shares the identical `adapters::Ingress` code path.
    #[test]
    fn config_fragment_burst_decodes_and_applies_without_a_registry() {
        let mut sim = Simulation::new();
        let group = ComputeDirect::build(&mut sim);

        let sid = StreamID {
            id: 11,
            compute_type: ComputeType::CU,
        };
        let cfg = ComputeDirectConfig {
            id: sid,
            targets: [None; NUM_PORTS],
            cu1: Some(Cu::UnaryMap(UnaryMapConfig {
                opc: Opcode::Id,
                input_idx: 0,
                output_idx: 0,
            })),
            cu2: Some(Cu::Accum(AccumulateConfig {
                opc: Opcode::AddBf16,
                rank: 1,
                init: 0,
                input_idx: 0,
                output_idx: 0,
            })),
            mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
            placement: None,
            order_index: 0,
        };
        let frags = cfg.to_fragments();
        assert!(
            frags.len() > 1,
            "a real per-field encoding spans more than one fragment"
        );
        let total = frags.len() as u8;
        let gid = GlobalPortID { sid, pid: 0 };
        for (i, payload) in frags.iter().enumerate() {
            group.recvs[0].enq(ChannelMessage {
                body: ChannelMessageBody::ConfigFragment {
                    idx: i as u8,
                    total,
                    payload: *payload,
                },
                id: gid,
                thread: 0,
            });
            group.recvs[0].commit();
            sim.run(1);
        }

        group.recvs[0].enq(ChannelMessage::data(
            Data::Tile(Tile::from_scalar(7)),
            1,
            1,
            0,
            gid,
        ));
        group.recvs[0].commit();
        let g = group.clone();
        let ok = sim.run_until(50, || g.is_done() && !g.printer_log.borrow().is_empty());
        assert!(
            ok,
            "config decoded from the fragment burst should run the pipeline to completion"
        );
        assert_eq!(group.printer_log.borrow().len(), 1);
    }
}

//! `Reconfigurable_PMU_3META_COMPUTE` (`src/SCU/Groups/Reconfigurable_PMU_3META_COMPUTE.bsv`).
//!
//! Fixed four-lane Scan-PMU: one Memory, eight Meta and six Compute stages.
//! The physical sequence matches the production Bluespec pipeline. Inactive
//! stages pass through; embedded IO/MMU memories remain separate.
//!
//! Per the project's current scope, the PMU's inter-mesh `neighbor_in`/
//! `neighbor_out` and BFS memory arbiter interfaces are not wired here —
//! see [`super::super::elements::memory_unit`]'s module docs.

use super::super::configs::{
    frag_tags, FragReader, FragWriter, FragmentCodec, ReconfigurableAnyConfig,
    ReconfigurableComputeUnitConfig, ReconfigurableMemoryUnitConfig, ReconfigurableMetaUnitConfig,
    SchedulableConfig,
};
use super::super::elements::{MemoryUnit, MetaUnit, MetaUnitExtra, ScalarUnit};
use crate::frag_struct;
use super::super::groups::adapters::{Egress, Ingress, Layer};
use super::super::params::{NUM_PORTS, NUM_THREADS};
use super::super::types::{
    ChannelMessage, ComputeType, GlobalPortID, Location, OrderIndex, StreamID, Tile,
};
use bsv_runtime::Simulation;
use std::cell::RefCell;
use std::rc::{Rc, Weak};

/// One PMU SRAM and 16 four-lane FIFO boundaries (no additional bulk store).
const GROUP_STAGES: usize = 15;
const META_STAGES: [usize; 8] = [1, 2, 4, 6, 8, 10, 13, 14];
const COMPUTE_STAGES: [usize; 6] = [3, 5, 7, 9, 11, 12];

#[derive(Clone, Debug, serde::Serialize)]
pub struct ScanPmuConfig {
    pub mu4: Option<ReconfigurableMetaUnitConfig>,
    pub mu5: Option<ReconfigurableMetaUnitConfig>,
    pub mu6: Option<ReconfigurableMetaUnitConfig>,
    pub mu7: Option<ReconfigurableMetaUnitConfig>,
    pub mu8: Option<ReconfigurableMetaUnitConfig>,
    pub cu2: Option<ReconfigurableComputeUnitConfig>,
    pub cu3: Option<ReconfigurableComputeUnitConfig>,
    pub cu4: Option<ReconfigurableComputeUnitConfig>,
    pub cu5: Option<ReconfigurableComputeUnitConfig>,
    pub cu6: Option<ReconfigurableComputeUnitConfig>,
}
frag_struct!(ScanPmuConfig { mu4, mu5, mu6, mu7, mu8, cu2, cu3, cu4, cu5, cu6 });

#[derive(Clone, Debug, serde::Serialize)]
pub struct Pmu3MetaComputeConfig {
    pub scan: Option<ScanPmuConfig>,
    pub id: StreamID,
    pub targets: [Option<GlobalPortID>; NUM_PORTS],
    pub pmu1: Option<ReconfigurableMemoryUnitConfig>,
    pub mu1: Option<ReconfigurableMetaUnitConfig>,
    pub mu2: Option<ReconfigurableMetaUnitConfig>,
    pub mu3: Option<ReconfigurableMetaUnitConfig>,
    pub cu1: Option<ReconfigurableComputeUnitConfig>,
    pub placement: Option<Location>,
    pub order_index: OrderIndex,
}

impl SchedulableConfig for Pmu3MetaComputeConfig {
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
        w.write_u16(frag_tags::PMU_3META_COMPUTE);
        self.encode(&mut w);
        w.into_vec()
    }
}
frag_struct!(Pmu3MetaComputeConfig {
    scan,
    id,
    targets,
    pmu1,
    mu1,
    mu2,
    mu3,
    cu1,
    placement,
    order_index
});

pub struct Pmu3MetaCompute {
    pub recvs: Layer,
    pub sends: Layer,
    /// Inter-stage FIFOs, `layers[0]` = ingress -> pmu1 ... `layers[15]` = mu8
    /// -> egress. Kept so a stalled run can report *which* stage traffic died
    /// at instead of only that the group never finished.
    pub layers: Vec<Layer>,
    pmu1: Rc<MemoryUnit>,
    metadata: Vec<Rc<MetaUnit>>,
    arithmetic: Vec<Rc<ScalarUnit>>,
    pub id: Rc<RefCell<Option<StreamID>>>,
    targets: Rc<RefCell<[Option<GlobalPortID>; NUM_PORTS]>>,
    pub printer_log: Rc<RefCell<Vec<ChannelMessage>>>,
}

impl Pmu3MetaCompute {
    pub fn build(sim: &mut Simulation) -> Rc<Pmu3MetaCompute> {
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
                compute_type: ComputeType::PMU,
            },
            pid: 0,
        };

        let pmu1 = Rc::new(MemoryUnit::new(
            dummy_id,
            sim.fifo(),
            sim.fifo(),
            sim.fifo(),
            sim.fifo(),
            sim.reg(true),
            layers[0].clone(),
            layers[1].clone(),
        ));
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
        let metadata: Vec<_> = META_STAGES.iter()
            .map(|&stage| mk_meta(layers[stage].clone(), layers[stage + 1].clone()))
            .collect();
        let arithmetic: Vec<_> = COMPUTE_STAGES.iter().map(|&stage| Rc::new(ScalarUnit::new(
            sim.reg_bank::<Option<Tile>, NUM_THREADS>(None),
            sim.reg_bank::<u8, NUM_THREADS>(0),
            sim.reg_bank::<bool, NUM_THREADS>(true),
            layers[stage].clone(), layers[stage + 1].clone(), dummy_id,
        ))).collect();

        Rc::new_cyclic(|weak: &Weak<Pmu3MetaCompute>| {
            let weak = weak.clone();
            let apply: Box<dyn Fn(ReconfigurableAnyConfig)> = Box::new(move |any| {
                if let ReconfigurableAnyConfig::Pmu3MetaCompute(cfg) = any {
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
            sim.add_module(pmu1.clone());
            for unit in &metadata { sim.add_module(unit.clone()); }
            for unit in &arithmetic { sim.add_module(unit.clone()); }
            sim.add_module(egress);

            Pmu3MetaCompute {
                recvs,
                sends,
                layers: layers.clone(),
                pmu1,
                metadata,
                arithmetic,
                id,
                targets,
                printer_log,
            }
        })
    }

    pub fn set_config(&self, cfg: Pmu3MetaComputeConfig) {
        *self.id.borrow_mut() = Some(cfg.id);
        *self.targets.borrow_mut() = cfg.targets;
        let gid = GlobalPortID {
            sid: cfg.id,
            pid: 0,
        };
        self.pmu1.set_id(gid);
        self.pmu1.reconfigure_mem(cfg.pmu1);
        let mut metadata = vec![cfg.mu1, cfg.mu2, cfg.mu3, None, None, None, None, None];
        let mut arithmetic = vec![None; 6];
        if let Some(sc) = cfg.scan {
            metadata[3..].clone_from_slice(&[sc.mu4, sc.mu5, sc.mu6, sc.mu7, sc.mu8]);
            arithmetic = vec![cfg.cu1, sc.cu2, sc.cu3, sc.cu4, sc.cu5, sc.cu6];
        } else {
            // Legacy config compatibility on the SAME physical Scan-PMU:
            // Memory/M1/M2/M3/C2, with all other stages bypassed.
            arithmetic[1] = cfg.cu1;
        }
        for (unit, config) in self.metadata.iter().zip(metadata) {
            unit.set_id(gid); unit.reconfigure(config);
        }
        for (unit, config) in self.arithmetic.iter().zip(arithmetic) {
            unit.set_id(gid); unit.reconfigure(config);
        }
    }

    /// The shared per-port target-`GlobalPortID` table this group's `Egress`
    /// stamps outgoing data with. Handed to a cross-chip ingress placement
    /// ([`super::super::multichip::MultiChipSystem::place_ingress`]) so each forward
    /// port's readiness handshake can issue its resolution `Request`
    /// **proactively at config time** — the target gpid is known here the
    /// moment the group is configured, before any data crosses the boundary,
    /// so readiness resolution overlaps with the cross-chip data latency.
    pub fn targets_handle(&self) -> Rc<RefCell<[Option<GlobalPortID>; NUM_PORTS]>> {
        self.targets.clone()
    }

    pub fn is_done(&self) -> bool {
        self.pmu1.all_outputs_end_token_dequeued()
            && self.metadata.iter().all(|u| u.all_outputs_end_token_dequeued())
            && self.arithmetic.iter().all(|u| u.all_outputs_end_token_dequeued())
            && self.layers.iter().flatten().all(|fifo| fifo.is_empty())
    }

    /// Number of streams currently held in this group's PMU store (debug aid).
    pub fn pmu1_stored_streams(&self) -> usize {
        self.pmu1.stored_streams()
    }

    /// See [`super::super::smu::Pmu::readback_utilization`].
    pub fn pmu1_readback_utilization(&self) -> (u64, u64, u64, u64) {
        self.pmu1.readback_utilization()
    }

    /// See [`super::super::smu::Pmu::store_input_availability`].
    pub fn pmu1_store_input_availability(&self) -> (u64, u64) {
        self.pmu1.store_input_availability()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::elasticy::types::Data;
    use bsv_runtime::Commit;

    /// With only the PMU stage configured (the other three Meta stages and
    /// the final Compute stage left `None`, hence trivially "done"),
    /// `is_done()` is driven entirely by the PMU finalizing its stream and
    /// emitting a token — proving the PMU stage is correctly wired into this
    /// group's completion tracking, without needing the (separately tested,
    /// in `elements::memory_unit`) store/readback round trip to also route
    /// through three more stages here.
    #[test]
    fn pmu_stage_alone_drives_group_completion() {
        let mut sim = Simulation::new();
        let group = Pmu3MetaCompute::build(&mut sim);
        let sid = StreamID {
            id: 6,
            compute_type: ComputeType::PMU,
        };
        group.set_config(Pmu3MetaComputeConfig {
            scan: None,
            id: sid,
            targets: [None; NUM_PORTS],
            pmu1: Some(ReconfigurableMemoryUnitConfig::Bufferize(
                crate::compiler::elasticy::configs::BufferizeConfig {
                    data_input_idx: 0,
                    rank: 0, // finalize on every element
                    storage_limit: 16,
                    token_output_idx: 1,
                    token_input_idx: 1,
                    data_output_idx: 0,
                    evict_priority: None,
                    accum_rank: None,
                    self_loop_repeat: 0,
                    self_loop_promotes: false,
                    parallel: None,
                    accum_reduces_t_st_level: false,
                    token_promotes_t_st_level: false,
                    passthrough: false,
                },
            )),
            mu1: None,
            mu2: None,
            mu3: None,
            cu1: None,
            placement: None,
            order_index: 0,
        });

        let gid = GlobalPortID { sid, pid: 0 };
        group.recvs[0].enq(ChannelMessage::data(
            Data::Tile(Tile::from_scalar(42)),
            0,
            1,
            0,
            gid,
        ));
        group.recvs[0].commit();

        let g = group.clone();
        let ok = sim.run_until(20, || g.is_done());
        assert!(
            ok,
            "PMU finalizing and emitting its token should be enough for the group to report done"
        );
        assert_eq!(group.pmu1.stored_streams(), 1);
    }
}

#[cfg(test)]
mod scan_pipeline_tests {
    use super::*;
    use crate::compiler::elasticy::{configs::{Opcode, PrinterConfig, UnaryMapConfig}, types::{Data, ChannelMessageBody}};
    use bsv_runtime::Commit;

    #[test]
    fn scan_pmu_last_compute_and_meta_stages_execute_after_reconfiguration() {
        let mut sim = Simulation::new();
        let group = Pmu3MetaCompute::build(&mut sim);
        for (iteration, value) in [7, 9].into_iter().enumerate() {
            let sid = StreamID { id: 50 + iteration as u32, compute_type: ComputeType::PMU };
            let cfg = Pmu3MetaComputeConfig {
                id: sid, targets: [None; NUM_PORTS], pmu1: None,
                mu1: None, mu2: None, mu3: None, cu1: None,
                scan: Some(ScanPmuConfig {
                    mu4: None, mu5: None, mu6: None, mu7: None,
                    mu8: Some(ReconfigurableMetaUnitConfig::Printer(PrinterConfig { input_idx: 0 })),
                    cu2: None, cu3: None, cu4: None, cu5: None,
                    cu6: Some(ReconfigurableComputeUnitConfig::UnaryMap(UnaryMapConfig {
                        opc: Opcode::SquareBf16, input_idx: 0, output_idx: 0,
                    })),
                }), placement: None, order_index: 0,
            };
            // Also round-trip the extended configuration through the scheduler codec.
            let fragments = cfg.to_fragments();
            let decoded = ReconfigurableAnyConfig::decode(&mut FragReader::new(&fragments));
            match decoded { ReconfigurableAnyConfig::Pmu3MetaCompute(c) => group.set_config(c), _ => panic!("wrong config kind") }
            group.recvs[0].enq(ChannelMessage::data(Data::Tile(Tile::from_scalar(value)), 1, 1, 0, GlobalPortID { sid, pid: 0 }));
            group.recvs[0].commit();
            assert!(sim.run_until(100, || group.printer_log.borrow().len() == iteration + 1 && group.is_done()));
            let log = group.printer_log.borrow();
            match &log[iteration].body {
                ChannelMessageBody::Data((Data::Tile(t), _, _, _)) | ChannelMessageBody::Inner((Data::Tile(t), _, _, _)) => assert_eq!(t.vals[0], value * value),
                other => panic!("unexpected output: {other:?}"),
            }
            assert!(group.layers.iter().flatten().all(|f| f.is_empty()));
        }
    }
}

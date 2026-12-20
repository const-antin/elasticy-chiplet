//! `Reconfigurable_IO_3META_PMU` (`src/SCU/Groups/Reconfigurable_IO_3META_PMU.bsv`).
//!
//! 5-stage tile: IOUnit -> Meta -> Meta -> Meta -> PMU. Off-chip DMA reads/writes
//! ([`IoUnit`], all 7 BSV sub-units) feeding three [`MetaUnit`]s, over the
//! same `Ingress`/`Egress` pattern as the other groups. Off-chip bandwidth
//! gating is wired in via the optional [`super::super::elements::OffchipCredit`].

use super::super::configs::{
    frag_tags, FragReader, FragWriter, FragmentCodec, ReconfigurableAnyConfig,
    ReconfigurableIoUnitConfig, ReconfigurableMemoryUnitConfig, ReconfigurableMetaUnitConfig,
    SchedulableConfig,
};
use super::super::elements::{IoUnit, MemoryUnit, MetaUnit, MetaUnitExtra, OffchipCredit};
use crate::frag_struct;
use super::super::groups::adapters::{Egress, Ingress, Layer};
use super::super::params::{NUM_PORTS, NUM_THREADS};
use super::super::types::{ChannelMessage, ComputeType, GlobalPortID, Location, OrderIndex, StreamID};
use bsv_runtime::Simulation;
use std::cell::RefCell;
use std::rc::{Rc, Weak};

/// 5 pipeline stages -> 6 FIFO layers.
const GROUP_STAGES: usize = 5;

#[derive(Clone, Debug, serde::Serialize)]
pub struct Io3MetaPmuConfig {
    pub id: StreamID,
    pub targets: [Option<GlobalPortID>; NUM_PORTS],
    pub io1: Option<ReconfigurableIoUnitConfig>,
    pub mu1: Option<ReconfigurableMetaUnitConfig>,
    pub mu2: Option<ReconfigurableMetaUnitConfig>,
    pub mu3: Option<ReconfigurableMetaUnitConfig>,
    pub pmu1: Option<ReconfigurableMemoryUnitConfig>,
    pub placement: Option<Location>,
    pub order_index: OrderIndex,
}

impl SchedulableConfig for Io3MetaPmuConfig {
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
        w.write_u16(frag_tags::IO_3META_PMU);
        self.encode(&mut w);
        w.into_vec()
    }
}
frag_struct!(Io3MetaPmuConfig {
    id,
    targets,
    io1,
    mu1,
    mu2,
    mu3,
    pmu1,
    placement,
    order_index
});

pub struct Io3MetaPmu {
    pub recvs: Layer,
    pub sends: Layer,
    io1: Rc<IoUnit>,
    mu1: Rc<MetaUnit>,
    mu2: Rc<MetaUnit>,
    mu3: Rc<MetaUnit>,
    pmu1: Rc<MemoryUnit>,
    pub id: Rc<RefCell<Option<StreamID>>>,
    targets: Rc<RefCell<[Option<GlobalPortID>; NUM_PORTS]>>,
    pub printer_log: Rc<RefCell<Vec<ChannelMessage>>>,
}

impl Io3MetaPmu {
    pub fn build(sim: &mut Simulation) -> Rc<Io3MetaPmu> {
        Self::build_with_offchip(sim, None)
    }

    pub fn build_with_offchip(sim: &mut Simulation, offchip: Option<OffchipCredit>) -> Rc<Io3MetaPmu> {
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
                compute_type: ComputeType::IO,
            },
            pid: 0,
        };

        let io1 = Rc::new(IoUnit::new(
            sim.reg([0u32; 8]),
            sim.reg(0u32),
            sim.reg(0i64),
            sim.reg(false),
            sim.reg((0u8, 0u8, 0u8)),
            sim.reg(true),
            dummy_id,
            offchip,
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
        let mu1 = mk_meta(layers[1].clone(), layers[2].clone());
        let mu2 = mk_meta(layers[2].clone(), layers[3].clone());
        let mu3 = mk_meta(layers[3].clone(), layers[4].clone());

        let pmu1 = Rc::new(MemoryUnit::new(
            dummy_id, sim.fifo(), sim.fifo(), sim.fifo(), sim.fifo(),
            sim.reg(true), layers[4].clone(), layers[5].clone(),
        ));

        Rc::new_cyclic(|weak: &Weak<Io3MetaPmu>| {
            let weak = weak.clone();
            let apply: Box<dyn Fn(ReconfigurableAnyConfig)> = Box::new(move |any| {
                if let ReconfigurableAnyConfig::Io3MetaPmu(cfg) = any {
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
            sim.add_module(io1.clone());
            sim.add_module(mu1.clone());
            sim.add_module(mu2.clone());
            sim.add_module(mu3.clone());
            sim.add_module(pmu1.clone());
            sim.add_module(egress);

            Io3MetaPmu {
                recvs,
                sends,
                io1,
                mu1,
                mu2,
                mu3,
                pmu1,
                id,
                targets,
                printer_log,
            }
        })
    }

    pub fn set_config(&self, cfg: Io3MetaPmuConfig) {
        *self.id.borrow_mut() = Some(cfg.id);
        *self.targets.borrow_mut() = cfg.targets;
        let gid = GlobalPortID {
            sid: cfg.id,
            pid: 0,
        };
        self.io1.set_id(gid);
        self.io1.reconfigure(cfg.io1);
        self.mu1.set_id(gid);
        self.mu1.reconfigure(cfg.mu1);
        self.mu2.set_id(gid);
        self.mu2.reconfigure(cfg.mu2);
        self.mu3.set_id(gid);
        self.mu3.reconfigure(cfg.mu3);
        self.pmu1.set_id(gid);
        self.pmu1.reconfigure_mem(cfg.pmu1);
    }

    pub fn is_done(&self) -> bool {
        self.io1.all_outputs_end_token_dequeued()
            && self.mu1.all_outputs_end_token_dequeued()
            && self.mu2.all_outputs_end_token_dequeued()
            && self.mu3.all_outputs_end_token_dequeued()
            && self.pmu1.all_outputs_end_token_dequeued()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::elasticy::configs::{
        ArLinearConfig, BufferizeConfig, PrinterConfig, ReconfigurableMetaUnitConfig as Mu,
    };
    use crate::compiler::elasticy::types::{ChannelMessageBody, Data, Tile};
    use bsv_runtime::Commit;

    #[test]
    fn ar_linear_addresses_flow_through_three_meta_stages_to_printer() {
        let mut sim = Simulation::new();
        let group = Io3MetaPmu::build(&mut sim);
        let sid = StreamID {
            id: 8,
            compute_type: ComputeType::IO,
        };
        group.set_config(Io3MetaPmuConfig {
            id: sid,
            targets: [None; NUM_PORTS],
            io1: Some(ReconfigurableIoUnitConfig::ArLinear(ArLinearConfig {
                output_idx: 0,
                out_shape: {
                    let mut s = [0u32; 8];
                    s[0] = 3;
                    s
                },
                stride: {
                    let mut s = [0i64; 8];
                    s[0] = 1;
                    s
                },
            })),
            mu1: Some(Mu::Promote(crate::compiler::elasticy::configs::PromoteConfig {
                input_idx: 0,
                output_idx: 0,
                rank: 255,
            })),
            mu2: Some(Mu::Promote(crate::compiler::elasticy::configs::PromoteConfig {
                input_idx: 0,
                output_idx: 0,
                rank: 255,
            })),
            mu3: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
            pmu1: None,
            placement: None,
            order_index: 0,
        });

        let g = group.clone();
        let ok = sim.run_until(50, || g.is_done() && g.printer_log.borrow().len() == 3);
        assert!(ok, "all 3 generated addresses should reach the printer");
        let log = group.printer_log.borrow();
        let vals: Vec<i64> = log
            .iter()
            .map(|m| match &m.body {
                ChannelMessageBody::Inner((Data::Tile(t), _, _, _)) => t.vals[0],
                other => panic!("unexpected body: {other:?}"),
            })
            .collect();
        assert_eq!(vals, vec![0, 1, 2]);
    }
    #[test]
    fn pmu_stage_alone_drives_group_completion() {
        let mut sim = Simulation::new();
        let group = Io3MetaPmu::build(&mut sim);
        let sid = StreamID {
            id: 6,
            compute_type: ComputeType::IO,
        };
        group.set_config(Io3MetaPmuConfig {
            id: sid,
            targets: [None; NUM_PORTS],
            pmu1: Some(ReconfigurableMemoryUnitConfig::Bufferize(BufferizeConfig {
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
            })),
            mu1: None,
            mu2: None,
            mu3: None,
            io1: None,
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

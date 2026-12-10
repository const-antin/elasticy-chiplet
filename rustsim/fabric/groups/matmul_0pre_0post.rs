//! `Reconfigurable_MATMUL_0PRE_0POST` (`src/SCU/Groups/Reconfigurable_MATMUL_0PRE_0POST.bsv`).
//!
//! 2-stage tile: Matmul -> Compute. Minimal group for matrix-multiply
//! workloads: a [`MatmulUnit`] feeds a [`ScalarUnit`] (typically configured as
//! an `Accum` K-reduction), over the same `Ingress`/`Egress` pattern as the
//! other groups. BSV uses `mkCommitLink` instead of `mkConnection` between the
//! two stages as a scheduling workaround for a hazard specific to its rule
//! scheduler; this engine's `Fifo` already commits deq-before-enq every
//! cycle, so a plain shared FIFO layer has no such hazard and needs no
//! analogous workaround.

use super::super::configs::{
    frag_tags, FragReader, FragWriter, FragmentCodec, ReconfigurableAnyConfig,
    ReconfigurableComputeUnitConfig, ReconfigurableMatmulUnitConfig, SchedulableConfig,
};
use super::super::elements::{MatmulGemmState, MatmulUnit, ScalarUnit};
use crate::frag_struct;
use super::super::groups::adapters::{Egress, Ingress, Layer};
use super::super::params::{NUM_PORTS, NUM_THREADS};
use super::super::types::{ChannelMessage, GlobalPortID, Location, OrderIndex, StreamID, Tile};
use bsv_runtime::Simulation;
use std::cell::RefCell;
use std::rc::{Rc, Weak};

/// 2 pipeline stages -> 3 FIFO layers.
const GROUP_STAGES: usize = 2;

#[derive(Clone, Debug, serde::Serialize)]
pub struct Matmul0Pre0PostConfig {
    pub id: StreamID,
    pub targets: [Option<GlobalPortID>; NUM_PORTS],
    pub mm1: Option<ReconfigurableMatmulUnitConfig>,
    pub cu1: Option<ReconfigurableComputeUnitConfig>,
    pub placement: Option<Location>,
    pub order_index: OrderIndex,
}

impl SchedulableConfig for Matmul0Pre0PostConfig {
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
        w.write_u16(frag_tags::MATMUL_0PRE_0POST);
        self.encode(&mut w);
        w.into_vec()
    }
}
frag_struct!(Matmul0Pre0PostConfig {
    id,
    targets,
    mm1,
    cu1,
    placement,
    order_index
});

pub struct Matmul0Pre0Post {
    pub recvs: Layer,
    pub sends: Layer,
    mm1: Rc<MatmulUnit>,
    cu1: Rc<ScalarUnit>,
    pub id: Rc<RefCell<Option<StreamID>>>,
    targets: Rc<RefCell<[Option<GlobalPortID>; NUM_PORTS]>>,
}

impl Matmul0Pre0Post {
    pub fn build(sim: &mut Simulation) -> Rc<Matmul0Pre0Post> {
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
        let dummy_id = GlobalPortID {
            sid: StreamID {
                id: 0,
                compute_type: super::super::types::ComputeType::MMU,
            },
            pid: 0,
        };

        let gemm = MatmulGemmState::new(sim);
        let mm1 = Rc::new(MatmulUnit::new(
            sim.reg_bank::<bool, NUM_THREADS>(true),
            layers[0].clone(),
            layers[1].clone(),
            gemm,
        ));
        let cu1 = Rc::new(ScalarUnit::new(
            sim.reg_bank::<Option<Tile>, NUM_THREADS>(None),
            sim.reg_bank::<u8, NUM_THREADS>(0),
            sim.reg_bank::<bool, NUM_THREADS>(true),
            layers[1].clone(),
            layers[2].clone(),
            dummy_id,
        ));

        Rc::new_cyclic(|weak: &Weak<Matmul0Pre0Post>| {
            let weak = weak.clone();
            let apply: Box<dyn Fn(ReconfigurableAnyConfig)> = Box::new(move |any| {
                if let ReconfigurableAnyConfig::Matmul0Pre0Post(cfg) = any {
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
            sim.add_module(mm1.clone());
            sim.add_module(cu1.clone());
            sim.add_module(egress);

            Matmul0Pre0Post {
                recvs,
                sends,
                mm1,
                cu1,
                id,
                targets,
            }
        })
    }

    pub fn set_config(&self, cfg: Matmul0Pre0PostConfig) {
        *self.id.borrow_mut() = Some(cfg.id);
        *self.targets.borrow_mut() = cfg.targets;
        self.mm1.reconfigure(cfg.mm1);
        self.cu1.set_id(GlobalPortID {
            sid: cfg.id,
            pid: 0,
        });
        self.cu1.reconfigure(cfg.cu1);
    }

    pub fn is_done(&self) -> bool {
        self.mm1.all_outputs_end_token_dequeued() && self.cu1.all_outputs_end_token_dequeued()
    }

    /// `(busy, idle)` cycle counts for the [`MatmulUnit`] stage -- see
    /// [`MatmulUnit::utilization`].
    pub fn mm1_utilization(&self) -> (u64, u64) {
        self.mm1.utilization()
    }

    /// `(busy, idle_no_weight, idle_wait_operand, idle_backpressure)` for the
    /// [`MatmulUnit`] stage -- see [`MatmulUnit::utilization_breakdown`].
    pub fn mm1_utilization_breakdown(&self) -> (u64, u64, u64, u64) {
        self.mm1.utilization_breakdown()
    }

    /// See [`MatmulUnit::idle_no_weight_after_first_compute`].
    pub fn mm1_idle_no_weight_after_first_compute(&self) -> u64 {
        self.mm1.idle_no_weight_after_first_compute()
    }

    /// See [`MatmulUnit::max_ring_len`].
    pub fn mm1_max_ring_len(&self) -> usize {
        self.mm1.max_ring_len()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::elasticy::configs::{
        AccumulateConfig, BinaryMapConfig, Opcode, ReconfigurableComputeUnitConfig as Cu,
        ReconfigurableMatmulUnitConfig as Mm,
    };
    use crate::compiler::elasticy::types::{ChannelMessageBody, ComputeType, Data};
    use bsv_runtime::Commit;

    #[test]
    fn multiply_then_accumulate_dot_product() {
        let mut sim = Simulation::new();
        let group = Matmul0Pre0Post::build(&mut sim);
        let sid = StreamID {
            id: 4,
            compute_type: ComputeType::MMU,
        };
        group.set_config(Matmul0Pre0PostConfig {
            id: sid,
            targets: [None; NUM_PORTS],
            mm1: Some(Mm::BinaryMap(BinaryMapConfig {
                opc: Opcode::MulBf16,
                input_idx: [0, 1],
                output_idx: 0,
                tokens_from_input_1: false,
                skip_stop_token_check: false,
            })),
            cu1: Some(Cu::Accum(AccumulateConfig {
                opc: Opcode::AddBf16,
                rank: 1,
                init: 0,
                input_idx: 0,
                output_idx: 0,
            })),
            placement: None,
            order_index: 0,
        });

        let gid = GlobalPortID { sid, pid: 0 };
        // A = [2, 3], W = [5, 7] -> dot = 2*5 + 3*7 = 31.
        let a = [(2i64, 0u8), (3, 1)];
        let w = [(5i64, 0u8), (7, 1)];
        for i in 0..2 {
            let end = u8::from(i == 1);
            group.recvs[0].enq(ChannelMessage::data(
                Data::Tile(Tile::from_scalar(a[i].0)),
                a[i].1,
                end,
                0,
                gid,
            ));
            group.recvs[1].enq(ChannelMessage::data(
                Data::Tile(Tile::from_scalar(w[i].0)),
                w[i].1,
                end,
                0,
                gid,
            ));
            group.recvs[0].commit();
            group.recvs[1].commit();
            sim.run(2);
        }

        let g = group.clone();
        let ok = sim.run_until(50, || g.is_done());
        assert!(ok, "matmul -> accum pipeline should complete");
    }

    #[test]
    fn output_layer_carries_the_reduced_tile() {
        let mut sim = Simulation::new();
        let group = Matmul0Pre0Post::build(&mut sim);
        let sid = StreamID {
            id: 5,
            compute_type: ComputeType::MMU,
        };
        let mut targets = [None; NUM_PORTS];
        let out_gid = GlobalPortID {
            sid: StreamID {
                id: 9,
                compute_type: ComputeType::IO,
            },
            pid: 0,
        };
        targets[0] = Some(out_gid);
        group.set_config(Matmul0Pre0PostConfig {
            id: sid,
            targets,
            mm1: Some(Mm::BinaryMap(BinaryMapConfig {
                opc: Opcode::MulBf16,
                input_idx: [0, 1],
                output_idx: 0,
                tokens_from_input_1: false,
                skip_stop_token_check: false,
            })),
            cu1: Some(Cu::Accum(AccumulateConfig {
                opc: Opcode::AddBf16,
                rank: 1,
                init: 0,
                input_idx: 0,
                output_idx: 0,
            })),
            placement: None,
            order_index: 0,
        });

        let gid = GlobalPortID { sid, pid: 0 };
        group.recvs[0].enq(ChannelMessage::data(
            Data::Tile(Tile::from_scalar(4)),
            1,
            1,
            0,
            gid,
        ));
        group.recvs[1].enq(ChannelMessage::data(
            Data::Tile(Tile::from_scalar(6)),
            1,
            1,
            0,
            gid,
        ));
        group.recvs[0].commit();
        group.recvs[1].commit();

        let sends0 = group.sends[0].clone();
        let ok = sim.run_until(50, || sends0.not_empty());
        assert!(ok, "result should reach the configured output port");
        let msg = sends0.first();
        assert_eq!(msg.id, out_gid);
        match msg.body {
            ChannelMessageBody::Data((Data::Tile(t), _, end, _)) => {
                assert_eq!(t.vals[0], 24, "4*6 = 24");
                assert_eq!(end, 1);
            }
            other => panic!("unexpected body: {other:?}"),
        }
    }
}

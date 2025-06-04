use std::collections::HashSet;
use dam::types::DAMType;

use crate::hwsim::graph::nodes::NodeID;

use super::stage::{StageHwConfig, StageRtConfig};


#[derive(Clone, Debug)]
pub struct HwConfig {
    pub stage_configs: Vec<StageHwConfig>, // alu_configs[row]
    pub tile_size: usize,
    pub num_register_sets: usize,
    pub num_vector_input_ports: usize,
    pub num_vector_outputs: usize,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct RtConfig {
    pub stage_configs: Vec<StageRtConfig>, // alu_configs[row][column]
    pub dequeue_from_inputs: HashSet<usize>, // The PCU only dequeues from input [register] when dequeue_from_inputs[register] == 1
    pub enqueue_to_outputs: HashSet<usize>, // The PCU only enqueues the result from self.data[simd_height][register] to output [register] when enqueue_to_outputs[register] == 1
    pub debug_id: NodeID, // This is just for debugging purposes, to identify the PCU in logs
}

impl DAMType for RtConfig {
    fn dam_size(&self) -> usize {
        std::mem::size_of::<RtConfig>()
    }
}
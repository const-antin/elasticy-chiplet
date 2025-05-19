/// Contains passes over PCUs and PMUs to calculate hardware metrics like Peak Flop Rate and Peak Bandwidth

use std::collections::HashSet;

use crate::hwsim::hwlib::{pcu, ppmu, stage::StageHwOp};
// use crate::hwsim::hwlib::primitive_pmu;

pub fn get_max_flops_per_cycle (pcus: &[pcu::PCU]) -> usize {
    pcus.iter().map(|pcu| {
        pcu.hw_config.stage_configs.iter().map(|stage_config| 
            stage_config.supported_ops.iter().map(|op| 
                match op {
                    StageHwOp::MAP(_aluop) =>  
                        pcu.hw_config.num_simd_lanes,
                    StageHwOp::ACCUMULATE(_aluop) => 
                        pcu.hw_config.num_simd_lanes,
                    _ => 0
                }
            ).sum::<usize>() // We assume that ops share the ALU
        ).sum::<usize>()
    }).sum()
}

pub fn get_max_io_bandwidth (pcus: &[pcu::PCU], pmus: &[ppmu::VPMU]) -> usize {
    todo!();
    /*
    let pcu_inputs = pcus.into_iter().flat_map(|pcu| pcu.rt_data.input.iter().map(|i| i.id()));
    let pmu_inputs = pmus.into_iter().flat_map(|pmu| {
        let data_requests = pmu.rt_data.token_input.iter().map(|i| i.id());
        let data_inputs = pmu.rt_data.data_input_from_pcu.iter().map(|i| i.id());
        data_requests.chain(data_inputs)
    });

    let pcu_outputs = pcus.into_iter().flat_map(|pcu| pcu.rt_data.output.iter().map(|i| i.id()));
    let pmu_outputs = pmus.into_iter().flat_map(|pmu| {
        let data_outputs = pmu.rt_data.data_output_to_pcu.iter().map(|i| i.id());
        let token_output = pmu.rt_data.token_output.iter().map(|i| i.as_ref().unwrap().id());
        data_outputs.chain(token_output)
    });

    let inputs: HashSet<_> = pcu_inputs.chain(pmu_inputs).collect();
    let outputs: HashSet<_> = pcu_outputs.chain(pmu_outputs).collect();

    // Find all external inputs and outputs by removing the internal channels
    let input_bandwidth: HashSet<_> = inputs.difference(&outputs).cloned().collect();
    let output_bandwidth: HashSet<_> = outputs.difference(&inputs).cloned().collect();

    // Bandwidth is the sum of the number of input and output channels
    input_bandwidth.len() + output_bandwidth.len()
     */
}
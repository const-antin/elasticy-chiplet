use std::collections::HashSet;

use crate::hwsim::{primitive_pmu, pcu};

// Returns max flops per cycle an architecture 
pub fn get_max_flops_per_cycle (pcus: &[pcu::PCU]) -> usize {
    pcus.iter().map(|pcu| 
        pcu.hw_config.stage_configs.iter().flat_map(|stage_config| 
            stage_config.supported_ops.iter().map(|op| 
                match op {
                    crate::hwsim::stage::StageHwOp::MAP(_aluop) =>  pcu.hw_config.num_simd_lanes,
                    crate::hwsim::stage::StageHwOp::Accumulate(_aluop) => pcu.hw_config.num_simd_lanes,
                    _ => 0
                }
            ).max() // We assume that ops share the ALU
        ).sum::<usize>()
    ).sum()
}

// Returns max bandwidth an architecture
pub fn get_max_bandwidth (pcus: &[pcu::PCU], pmus: &[primitive_pmu::PrimitivePMU]) -> usize {
    // Function looks for the inputs and outputs in the graph and calculates the bandwidth
    
    // Find every input in the graph thats not the output of another node 
    // This is our input bandwidth
    
    // Find every output in the graph thats not the input of another node
    // This is our output bandwidth

    // Return the max of the two. 
    // TODO: This might not be the desired behavior, maybe the sum is more appropriate

    let pcu_inputs = pcus.into_iter().flat_map(|pcu| pcu.rt_data.input.iter().map(|i| i.id()));
    let pmu_inputs = pmus.into_iter().flat_map(|pmu| {
        let data_requests = pmu.rt_data.data_request.iter().map(|i| i.id());
        let data_inputs = pmu.rt_data.input_data.id();
        data_requests.chain(std::iter::once(data_inputs))
    });

    let pcu_outputs = pcus.into_iter().flat_map(|pcu| pcu.rt_data.output.iter().map(|i| i.id()));
    let pmu_outputs = pmus.into_iter().flat_map(|pmu| {
        let data_outputs = pmu.rt_data.data_send.iter().map(|i| i.id());
        let token_output = pmu.rt_data.token_output.iter().map(|i| i.id());
        data_outputs.chain(token_output)
    });

    let inputs: HashSet<_> = pcu_inputs.chain(pmu_inputs).collect();
    let outputs: HashSet<_> = pcu_outputs.chain(pmu_outputs).collect();

    let input_bandwidth: HashSet<_> = inputs.difference(&outputs).cloned().collect();
    let output_bandwidth: HashSet<_> = outputs.difference(&inputs).cloned().collect();

    input_bandwidth.len().max(output_bandwidth.len())
}
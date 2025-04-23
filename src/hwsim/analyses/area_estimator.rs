use crate::hwsim::hwlib::{pcu::PCU, primitive_pmu::PrimitivePMU, stage::{ALUOp, StageHwConfig, StageHwOp}};

/// Estimates the total area of a design. 
/// Example Usage: Hints to an optimizer that tries to increase design performance while
///                keeping the area as low as possible.

// TODO: These area estimates are completely made up and very lousy! 
//       Do some actual hardware measurements to get better estimates.

#[allow(dead_code)]
pub(crate) fn estimate_pcu_area(pcu: &PCU) -> f64 {
    pcu.hw_config.num_simd_lanes as f64 * 
        pcu.hw_config.stage_configs.iter()
        .map(|stage| 
            estimate_stage_area(stage)
        ).sum::<f64>()
}

fn estimate_stage_area(stage: &StageHwConfig) -> f64 {
    stage.supported_ops.iter()
    .map(|op| 
        estimate_op_area(op)
    ).sum::<f64>()
}

fn estimate_op_area(op: &StageHwOp) -> f64 {
    match op {
        StageHwOp::MAP(aluop) => estimate_alu_op_area(aluop),
        StageHwOp::ACCUMULATE(aluop) => estimate_alu_op_area(aluop),
        StageHwOp::CONCAT => 2.0,
        StageHwOp::ENUMERATE => 2.0,
        StageHwOp::FLATTEN => 2.0,
        StageHwOp::FLATMAP => 2.0,
        StageHwOp::BROADCAST => 2.0,
        StageHwOp::REPEAT_N => 2.0,
        StageHwOp::REPEAT_REF => 2.0,
        StageHwOp::REPEAT_STATIC => 2.0,
        StageHwOp::RESHAPE => 2.0,
        StageHwOp::REASSEMBLE => 2.0,
        StageHwOp::PARALLELIZE => 2.0,
        StageHwOp::PARTITION => 2.0,
        StageHwOp::PROMOTE => 2.0,
        StageHwOp::SCAN(aluop) => estimate_alu_op_area(aluop),
    }
}

fn estimate_alu_op_area(op: &ALUOp) -> f64 {
    let area = match op {
        ALUOp::ADD_I32 => 2,
        ALUOp::SUB_I32 => 2,
        ALUOp::MUL_I32 => 3,
        ALUOp::DIV_I32 => 4,
        ALUOp::EXP_I32 => 6,
        ALUOp::MAX_I32 => 2,
        ALUOp::MIN_I32 => 2,
        ALUOp::ADD_FP32 => 4,
        ALUOp::SUB_FP32 => 4,
        ALUOp::MUL_FP32 => 5,
        ALUOp::DIV_FP32 => 8,
        ALUOp::EXP_FP32 => 8,
        ALUOp::MAX_FP32 => 4,
        ALUOp::MIN_FP32 => 4,
        ALUOp::ID => 0,
        ALUOp::SQUARE_FP32 => 5,
        ALUOp::SQUARE_I32 => 3,
        ALUOp::POW_FP32 => 7,
        ALUOp::POW_I32 => 5,
        ALUOp::TANH_FP32 => 10,
        ALUOp::TANH_I32 => 8,
        ALUOp::LT_I32 => 2,
        ALUOp::LT_FP32 => 4,
        ALUOp::SCALE_ADD_I32 => 3,
        ALUOp::SCALE_ADD_FP32 => 6,
    };
    area as f64
}

#[allow(dead_code)]
pub(crate) fn estimate_pmu_area(pmu: &PrimitivePMU) -> f64 {
    pmu.hw_config.input_simd.iter().sum::<usize>() as f64 +
    pmu.hw_config.output_simd.iter().sum::<usize>() as f64 +
    pmu.hw_config.num_outputs as f64 +
    pmu.hw_config.storage_num_values as f64
}
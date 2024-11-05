// PipelineStage consisting out of ALU's and Registers
use dam::structures::Time;

use crate::hwsim::{alu::{ALUInput, ALURtConfig}, scalar::Scalar};

#[derive(Debug)]
pub struct PipelineStage {
    pub alu_config: ALURtConfig, 
    pub simd: usize,             // number of ALUs in the pipeline stage
    pub num_register_sets: usize,   // number of target registers for each ALU
    pub data: Vec<Vec<Scalar>>,  
}

impl PipelineStage {
    pub fn new(alu_config: ALURtConfig, simd: usize, num_register_sets: usize) -> PipelineStage {

        PipelineStage {
            alu_config: alu_config,
            data: vec![vec![Scalar::I32(0); simd]; num_register_sets],
            num_register_sets: num_register_sets,
            simd: simd,
        }
    }

    // Returns time after pipeline stage completion
    // The input is a Vec<Vec<Scalar>> because the PCU has multiple inputs. 
    // For the 2nd..nth pipeline stage, the outer Vec is always of length 1.

    // TODO: All values move in lockstep. Values that are not computed on are simply forwarded.
    pub fn iterate(&mut self, prev_stage: &Vec<Vec<Scalar>>, time: Time) -> (&Vec<Vec<Scalar>>, Time) {

        let mut next_data = vec![vec![Scalar::I32(0); self.simd]; self.num_register_sets];

        for i in 0..prev_stage.len() {
            for j in 0..prev_stage[i].len() {
                next_data[i][j] = prev_stage[i][j].clone();
            }
        }

        for s_idx in 0..self.simd {

            let lhs = self.get_input(&self.alu_config.in_a, prev_stage, s_idx);
            let rhs = self.get_input(&self.alu_config.in_b, prev_stage, s_idx);

            next_data[self.alu_config.target][s_idx] = self.alu_config.op.apply(&lhs, &rhs)
        }
        self.data = next_data;
        (&self.data, time + self.alu_config.op.delay() as u64)
    }

    pub fn get_delay(&self) -> u64 {
        self.alu_config.op.delay() as u64
    }

    fn get_input(&self, alu_input: &ALUInput, prev_stage: &Vec<Vec<Scalar>>, simd_idx: usize) -> Scalar {
        match alu_input {
            ALUInput::NEXT(register_sel) => self.data
                .get(*register_sel).expect("Error: Selected Pipeline Register Set does not exist.")
                .get(simd_idx).expect("Error: ALU Input NEXT({register_sel}) does not exist.")
                .clone(),
            ALUInput::PREV(register_sel) => prev_stage
                .get(*register_sel).expect("Error: Selected Pipeline Register Set does not exist.")
                .get(simd_idx).expect("Error: ALU Input NEXT({register_sel}) does not exist.")
                .clone(),
            ALUInput::PREV_BELOW(register_sel) => prev_stage[*register_sel].get(simd_idx+1)
                .expect(r#"Selected ALU Input "PREV_BELOW" does not exist."#).clone(),
            ALUInput::CONSTANT(x) => x.clone()
        }
    }
}

#[cfg(test)]
mod tests {
    use dam::structures::Time;

    use crate::hwsim::scalar::Scalar;
    use crate::hwsim::alu::{ALUInput, ALUOp, ALURtConfig};
    use super::PipelineStage;

    fn prepare(simd: usize, depth: usize) -> PipelineStage {
        let alu_rt_config_1 = ALURtConfig {
            op: ALUOp::ADD_I32,
            in_a: ALUInput::PREV(0),
            in_b: ALUInput::NEXT(0),
            target: 0
        };
        PipelineStage::new(alu_rt_config_1, simd, depth)
    }
    
    #[test]
    fn pipeline_holds_state_test() {
        let t_0 = Time::new(0);
        let mut pl = prepare(1, 1);
        let input = vec![vec![Scalar::I32(1)]];

        let (_, t_1) = pl.iterate(&input, t_0);
        assert_eq!(pl.data[0][0], Scalar::I32(1));
        let _ = pl.iterate(&input, t_1);
        assert_eq!(pl.data[0][0], Scalar::I32(2));
    }

    #[test]
    fn empty_pipeline_forwards_test() {
        let t_0 = Time::new(0);
        let mut pl = prepare(4, 5);
        let input = vec![vec![Scalar::I32(1); 4]; 5];

        let (out_1, t_1) = pl.iterate(&input, t_0);
        assert_eq!(out_1[0][0], Scalar::I32(1));

        // Check the accumulation works correctly on simd 0, register 0
        let (out_2, _) = pl.iterate(&vec![vec![Scalar::I32(2); 4]; 5], t_1);
        assert_eq!(out_2[0][0], Scalar::I32(3));

        // Check the forwarding works correctly on simd 0, register 1
        assert_eq!(out_2[1][0], Scalar::I32(2));
    }

}
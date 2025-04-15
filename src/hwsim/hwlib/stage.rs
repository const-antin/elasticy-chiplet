use std::{collections::HashSet, hash::Hash};

use num::pow::Pow;

use crate::hwsim::scalar::Scalar;

use super::pcu::PCUData;

// This should maybe be moved to pcu.rs or to pipeline_stage.rs.
// TODO: Change the names instead of supressing the warnings.
#[allow(non_camel_case_types)]
#[derive(Clone, Copy, Debug)]
pub enum ALUInput {
    PREV(usize), PREV_BELOW(usize), NEXT(usize), CONSTANT(Scalar) // The usize is the index of the vector input to use. 
}

#[derive(PartialEq, Eq, Hash, Copy, Clone, Debug)]
#[allow(non_camel_case_types)]
pub enum ALUOp {
    ADD_I32, SUB_I32, MUL_I32, DIV_I32, EXP_I32, MAX_I32, MIN_I32, POW_I32, COS_I32, SIN_I32, LEQ_I32, MODULO_I32, NEGATE_I32,
    ADD_FP32, SUB_FP32, MUL_FP32, DIV_FP32, EXP_FP32, MAX_FP32, MIN_FP32, POW_FP32, COS_FP32, SIN_FP32, LEQ_FP32, MODULO_FP32, NEGATE_FP32,
    ID
}

#[allow(non_camel_case_types)]
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum StageHwOp {
    MAP(ALUOp),
    ACCUMULATE(ALUOp), 
    BROADCAST,
    REPEAT_N, 
    REPEAT_REF,
    RESHAPE, 
    REASSEMBLE,
    PARTITION,
    PROMOTE,
    FLATTEN,
    FLATMAP
}

#[derive(Clone, Debug)]
#[allow(non_camel_case_types)]
pub enum StageRtOp {
    MAP(ALUOp, Vec<ALUInput>, usize),
    Accumulate(ALUOp, Vec<ALUInput>, usize, usize),
    BROADCAST(usize, usize, usize),
    REPEAT_N(usize, usize, usize),
    REPEAT_REF(usize, usize, usize),
    RESHAPE(usize, usize, Vec<usize>, Vec<usize>, Option<PCUData>), 
    REASSEMBLE(Vec<usize>, usize, usize),
    PARTITION(usize, usize, Vec<usize>),
    PROMOTE(usize, usize, usize),
    FLATTEN(usize, usize, Vec<usize>),
    FLATMAP(usize, usize, usize)
}

#[derive(Clone, Debug)]
pub struct StageRtConfig {
    pub op: StageRtOp
}

#[derive(Clone, Debug)]
pub struct StageHwConfig {
    pub supported_ops: HashSet<StageHwOp>
}

impl ALUOp { 
    pub fn delay(&self) -> u64 { 
        match self {
            Self::ADD_I32 => 1,
            Self::SUB_I32 => 1,
            Self::MUL_I32 => 2,
            Self::DIV_I32 => 4,
            Self::MAX_I32 => 1,
            Self::MIN_I32 => 1,
            Self::EXP_I32 => 8,
            Self::POW_I32 => 8,
            Self::COS_I32 => 8,
            Self::NEGATE_I32 => 1,
            Self::SIN_I32 => 8,
            Self::LEQ_I32 => 8,
            Self::MODULO_I32 => 8,
            Self::ADD_FP32 => 2,
            Self::SUB_FP32 => 2,
            Self::MUL_FP32 => 3,
            Self::DIV_FP32 => 5,
            Self::MAX_FP32 => 2,
            Self::MIN_FP32 => 2,
            Self::EXP_FP32 => 8,
            Self::POW_FP32 => 8,
            Self::COS_FP32 => 8,
            Self::SIN_FP32 => 8,
            Self::LEQ_FP32 => 8,
            Self::MODULO_FP32 => 8,
            Self::NEGATE_FP32 => 1,
            Self::ID => 1,
            Self::SQUARE_FP32 => 3,
            Self::SQUARE_I32 => 2,
            Self::POW_FP32 => 5,
            Self::POW_I32 => 4,
            Self::TANH_FP32 => 6,
            Self::TANH_I32 => 5
        }
    }

    pub fn apply_simd(&self, values: Vec<Vec<Scalar>>) -> Vec<Scalar> {
        // Assert that all inner dimensions are equal: s
        let inner_dim = values[0].len();
        assert!(values.iter().all(|v| v.len() == inner_dim), "Inner dimensions of SIMD values are not equal.");

        // Run apply for each element in the inner dimension:
        let mut result = Vec::with_capacity(inner_dim);
        for i in 0..inner_dim {
            let element: Vec<_> = values.iter().map(|v| &v[i]).collect();
            result.push(self.apply(&element));
        }
        result
    }

    pub fn apply(&self, values: &[&Scalar]) -> Scalar {
        match (self, &values[..]) {
            (Self::ADD_I32, &[Scalar::I32(x), Scalar::I32(y)]) => Scalar::I32(x + y),
            (Self::SUB_I32, &[Scalar::I32(x), Scalar::I32(y)]) => Scalar::I32(x - y),
            (Self::MUL_I32, &[Scalar::I32(x), Scalar::I32(y)]) => Scalar::I32(x * y),
            (Self::DIV_I32, &[Scalar::I32(x), Scalar::I32(y)]) => Scalar::I32(x / y),
            (Self::EXP_I32, &[Scalar::I32(x), Scalar::I32(y)]) => Scalar::I32(x.pow(*y as u32)),
            (Self::MAX_I32, &[Scalar::I32(x), Scalar::I32(y)]) => Scalar::I32(*x.max(y)),
            (Self::MIN_I32, &[Scalar::I32(x), Scalar::I32(y)]) => Scalar::I32(*x.min(y)),
            (Self::POW_I32, &[Scalar::I32(x), Scalar::I32(y)]) => Scalar::I32(x.pow(*y as u32)),
            (Self::COS_I32, &[Scalar::I32(x), _]) => Scalar::FP32((*x as f32).cos()),
            (Self::NEGATE_I32, &[Scalar::I32(x), _]) => Scalar::I32(-x),
            (Self::SIN_I32, &[Scalar::I32(x), _]) => Scalar::FP32((*x as f32).sin()),
            (Self::LEQ_I32, &[Scalar::I32(x), Scalar::I32(y)]) => Scalar::I32((x <= y) as i32),
            (Self::MODULO_I32, &[Scalar::I32(x), Scalar::I32(y)]) => Scalar::I32(x % y),
            (Self::ADD_FP32, &[Scalar::FP32(x), Scalar::FP32(y)]) => Scalar::FP32(x + y),
            (Self::SUB_FP32, &[Scalar::FP32(x), Scalar::FP32(y)]) => Scalar::FP32(x - y),
            (Self::MUL_FP32, &[Scalar::FP32(x), Scalar::FP32(y)]) => Scalar::FP32(x * y),
            (Self::DIV_FP32, &[Scalar::FP32(x), Scalar::FP32(y)]) => Scalar::FP32(x / y),
            (Self::MAX_FP32, &[Scalar::FP32(x), Scalar::FP32(y)]) => Scalar::FP32(x.max(*y)),
            (Self::MIN_FP32, &[Scalar::FP32(x), Scalar::FP32(y)]) => Scalar::FP32(x.min(*y)),
            (Self::EXP_FP32, &[Scalar::FP32(x)]) => Scalar::FP32(x.exp()),
            (Self::POW_FP32, &[Scalar::FP32(x), Scalar::FP32(y)]) => Scalar::FP32(x.pow(*y)),
            (Self::COS_FP32, &[Scalar::FP32(x), _]) => Scalar::FP32((*x as f32).cos()),
             (Self::NEGATE_FP32, &[Scalar::FP32(x), _]) => Scalar::FP32(-x),
            (Self::SIN_FP32, &[Scalar::FP32(x), _]) => Scalar::FP32((*x as f32).sin()),
            (Self::LEQ_FP32, &[Scalar::FP32(x), Scalar::FP32(y)]) => Scalar::FP32((x <= y) as u32 as f32),
            (Self::MODULO_FP32, &[Scalar::FP32(x), Scalar::FP32(y)]) => Scalar::FP32(x % y),
            (Self::ID, &[x, _]) => x.clone(),
            (Self::SQUARE_FP32, &[Scalar::FP32(x)]) => Scalar::FP32(x * x),
            (Self::SQUARE_I32, &[Scalar::I32(x)]) => Scalar::I32(x * x),
            (Self::POW_FP32, &[Scalar::FP32(x), Scalar::FP32(y)]) => Scalar::FP32(x.powf(*y)),
            (Self::POW_I32, &[Scalar::I32(x), Scalar::I32(y)]) => Scalar::I32(x.pow(*y as u32)),
            (Self::TANH_FP32, &[Scalar::FP32(x)]) => Scalar::FP32(x.tanh()),
            (Self::TANH_I32, &[Scalar::I32(x)]) => Scalar::FP32((*x as f32).tanh()),
            _ => {
                panic!("Unsupported arithmetic operation! Operation: {:?} {:?}", self, values)
            }
        }
    }

    pub fn is_floating_point_op(&self) -> bool {
        match self {
            Self::ADD_FP32 | Self::SUB_FP32 | Self::MUL_FP32 | Self::DIV_FP32 | Self::EXP_FP32 | Self::MAX_FP32 | Self::MIN_FP32 => true,
            _ => false
        }
    }
}

#[cfg(test)]
mod tests {
    use crate::hwsim::scalar::Scalar;
    use super::ALUOp;

    #[test]
    fn test_alu_op_int_add() {
        let op = ALUOp::ADD_I32;
        let v1 = Scalar::I32(5);
        let v2 = Scalar::I32(10);
        let r = op.apply(&vec![&v1, &v2]);
        if let Scalar::I32(x) = r {
            assert_eq!(x, 15, "Failed addition.")
        } else {
            assert!(false, "Wrong resulting type.")
        }
    }
}
use std::{collections::HashSet, hash::Hash};

use dam::types::DAMType;
use num::pow::Pow;

use crate::hwsim::{scalar::Scalar, types::Tile};

// This should maybe be moved to pcu.rs or to pipeline_stage.rs.
// TODO: Change the names instead of supressing the warnings.
#[allow(non_camel_case_types)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum ALUInput {
    PREV(usize), PREV_BELOW(usize), NEXT(usize), CONSTANT(Scalar) // The usize is the index of the vector input to use. 
}

#[derive(PartialEq, Eq, Hash, Copy, Clone, Debug)]
#[allow(non_camel_case_types)]
pub enum ALUOp {
    ADD_I32, SUB_I32, MUL_I32, DIV_I32, LT_I32, EXP_I32, MAX_I32, MIN_I32, POW_I32, COS_I32, SIN_I32, LEQ_I32, MODULO_I32, NEGATE_I32,
    ADD_FP32, SUB_FP32, MUL_FP32, DIV_FP32, LT_FP32, EXP_FP32, MAX_FP32, MIN_FP32, POW_FP32, COS_FP32, SIN_FP32, LEQ_FP32, MODULO_FP32, NEGATE_FP32,
    ID, SQUARE_FP32, SQUARE_I32, TANH_FP32, TANH_I32, SCALE_ADD_I32, SCALE_ADD_FP32, SILU_I32, SILU_FP32,
    MATMUL_I32, MATMUL_FP32, MATMUL_T_I32, MATMUL_T_FP32
}

#[allow(non_camel_case_types)]
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum StageHwOp {
    MAP(ALUOp),
    ACCUMULATE(ALUOp), 
    ACCUMULATE_BIG_TILE(ALUOp),
    BROADCAST,
    CONCAT,
    ENUMERATE,
    FLATTEN,
    FLATMAP,
    REPEAT_N,
    REPEAT_REF,
    REPEAT_STATIC,
    RESHAPE, 
    REASSEMBLE,
    ROTATE,
    PARALLELIZE,
    PARTITION,
    PROMOTE,
    SCAN(ALUOp),
    SPATIAL_MATMUL_T,
}

#[derive(Clone, Debug, PartialEq)]
#[allow(non_camel_case_types)]
pub enum StageRtOp {
    MAP {
        op: ALUOp,
        inputs: Vec<ALUInput>,
        output: usize,
        id: usize
    },
    ACCUMULATE_BIG_TILE {
        op: ALUOp,
        input_in: usize,
        input_partial_sum: usize,
        output_partial_sum: usize,
        sum: usize,
        rank: usize,
        id: usize
    },
    ACCUMULATE {
        op: ALUOp,
        inputs: Vec<ALUInput>,
        output: usize,
        rank: usize,
        init: Scalar,
        id: usize
    },
    BROADCAST {
        input: usize,
        outputs: Vec<usize>,
        id: usize
    },
    CONCAT {
        input1: usize,
        input2: usize,
        output: usize,
        rank: usize,
        id: usize
    },
    ENUMERATE {
        input: usize,
        outputs: Vec<usize>,
        rank: usize,
        id: usize
    },
    FLATTEN {
        input: usize,
        output: usize,
        ranks: Vec<usize>,
        id: usize
    },
    FLATMAP {
        input: usize,
        output: usize,
        rank: usize,
        id: usize
    },
    REPEAT_N {
        input: usize,
        count: usize,
        output: usize,
        id: usize
    },
    REPEAT_REF {
        input: usize,
        reference: usize,
        output: usize,
        rank: usize,
        id: usize
    },
    REPEAT_STATIC {
        input: usize,
        output: usize,
        count: usize,
        id: usize
    },
    RESHAPE {
        input: usize,
        output: usize,
        split_dims: Vec<usize>,
        chunk_sizes: Vec<usize>,
        elem: Option<Tile>,
        id: usize
    },
    REASSEMBLE {
        inputs: Vec<usize>,
        output: usize,
        rank: usize,
        id: usize
    },
    ROTATE {
        input: usize,
        outputs: Vec<usize>,
        reset_rank: usize,
        id: usize
    },
    PARALLELIZE {
        input: usize,
        outputs: Vec<usize>,
        rank: usize,
        id: usize
    },
    PARTITION {
        input: usize,
        sel: usize,
        rank: usize,
        outputs: Vec<usize>,
        id: usize
    },
    PROMOTE {
        input: usize,
        output: usize,
        rank: usize,
        id: usize
    },
    SCAN {
        op: ALUOp,
        inputs: Vec<ALUInput>,
        output: usize,
        init: Option<Tile>,
        rank: usize,
        id: usize
    },
    SPATIAL_MATMUL_T {
        a_in: usize,
        a_out: Option<usize>,
        psum_in: Option<usize>,
        psum_out: usize,
        b_in: usize,
        b_out: Option<usize>,
        row_position: usize,
        num_rows: usize,
        bottom_right: bool,
        id: usize
    }
}

impl StageRtOp {
    pub fn get_reads(&self) -> Vec<usize> {
        match self {
            StageRtOp::MAP { inputs, .. } => inputs.iter().filter_map(|input| match input {
                        ALUInput::PREV(idx) => Some(*idx),
                        ALUInput::PREV_BELOW(idx) => Some(*idx),
                        ALUInput::NEXT(idx) => Some(*idx),
                        ALUInput::CONSTANT(_) => None,
                    }).collect(),
            StageRtOp::ACCUMULATE_BIG_TILE { input_in, input_partial_sum, .. } => vec![*input_in, *input_partial_sum],
            StageRtOp::ACCUMULATE { inputs, .. } => inputs.iter().filter_map(|input| match input {
                        ALUInput::PREV(idx) => Some(*idx),
                        ALUInput::PREV_BELOW(idx) => Some(*idx),
                        ALUInput::NEXT(idx) => Some(*idx),
                        ALUInput::CONSTANT(_) => None,
                    }).collect(),
            StageRtOp::BROADCAST { input, .. } => vec![*input],
            StageRtOp::CONCAT { input1, input2, .. } => vec![*input1, *input2],
            StageRtOp::ENUMERATE { input, .. } => vec![*input],
            StageRtOp::FLATTEN { input, .. } => vec![*input],
            StageRtOp::FLATMAP { input, .. } => vec![*input],
            StageRtOp::REPEAT_N { input, count, .. } => vec![*input, *count],
            StageRtOp::REPEAT_REF { input, reference, .. } => vec![*input, *reference],
            StageRtOp::REPEAT_STATIC { input, .. } => vec![*input],
            StageRtOp::RESHAPE { input, .. } => vec![*input],
            StageRtOp::REASSEMBLE { inputs, .. } => inputs.clone(),
            StageRtOp::ROTATE { input, .. } => vec![*input],
            StageRtOp::PARALLELIZE { input, .. } => vec![*input],
            StageRtOp::PARTITION { input, .. } => vec![*input],
            StageRtOp::PROMOTE { input, .. } => vec![*input],
            StageRtOp::SCAN { inputs, .. } => inputs.iter().filter_map(|input| match input {
                        ALUInput::PREV(idx) => Some(*idx),
                        ALUInput::PREV_BELOW(idx) => Some(*idx),
                        ALUInput::NEXT(idx) => Some(*idx),
                        ALUInput::CONSTANT(_) => None,
                    }).collect(),
            StageRtOp::SPATIAL_MATMUL_T { a_in, psum_in, b_in, .. } => {
                vec![*a_in, *b_in]
                    .into_iter()
                    .chain(psum_in.iter().copied())
                    .collect()
            },
        }   
    }

    pub fn get_writes(&self) -> Vec<usize> {
        match self {
            StageRtOp::MAP { output, .. } => vec![*output],
            StageRtOp::ACCUMULATE { output, .. } => vec![*output],
            StageRtOp::ACCUMULATE_BIG_TILE { output_partial_sum, sum, .. } => vec![*output_partial_sum, *sum],
            StageRtOp::BROADCAST { outputs, .. } => outputs.clone(),
            StageRtOp::CONCAT { output, .. } => vec![*output],
            StageRtOp::ENUMERATE { outputs, .. } => outputs.clone(),
            StageRtOp::FLATTEN { output, .. } => vec![*output],
            StageRtOp::FLATMAP { output, .. } => vec![*output],
            StageRtOp::REPEAT_N { output, .. } => vec![*output],
            StageRtOp::REPEAT_REF { output, .. } => vec![*output],
            StageRtOp::REPEAT_STATIC { output, .. } => vec![*output],
            StageRtOp::RESHAPE { output, .. } => vec![*output],
            StageRtOp::REASSEMBLE { output, .. } => vec![*output],
            StageRtOp::ROTATE { outputs, .. } => outputs.clone(),
            StageRtOp::PARALLELIZE { outputs, .. } => outputs.clone(),
            StageRtOp::PARTITION { outputs, .. } => outputs.clone(),
            StageRtOp::PROMOTE { output, .. } => vec![*output],
            StageRtOp::SCAN { output, .. } => vec![*output],
            StageRtOp::SPATIAL_MATMUL_T { a_out, b_out, psum_out, .. } => {
                vec![*psum_out]
                    .into_iter()
                    .chain(a_out.iter().copied())
                    .chain(b_out.iter().copied())
                    .collect()
            },
        }
    }
}

impl DAMType for StageRtOp {
    fn dam_size(&self) -> usize {
        std::mem::size_of::<StageRtOp>()
    }
}

impl Default for StageRtOp {
    fn default() -> Self {
        panic!("This is just a placeholder. Use the specific variant instead.")
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct StageRtConfig(pub StageRtOp);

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
            Self::LT_I32 => 3,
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
            Self::LT_FP32 => 3,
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
            Self::TANH_FP32 => 6,
            Self::TANH_I32 => 5,
            Self::MATMUL_I32 => 10,
            Self::MATMUL_FP32 => 10,
            Self::MATMUL_T_I32 => 10,
            Self::MATMUL_T_FP32 => 10,
            Self::SCALE_ADD_I32 => 5,
            Self::SCALE_ADD_FP32 => 5,
            Self::SILU_I32 => 5,
            Self::SILU_FP32 => 5,
        }
    }

    /// Applies the ALU operation to a 2D tile of values.
    /// `values` is a Vec of input tensors, each shaped as [rows][cols].
    /// All input tensors must have the same shape.
    pub fn apply_tiled(&self, values: Vec<Vec<Vec<Scalar>>>) -> Result<Vec<Vec<Scalar>>, ()> {
        let rows = values[0].len();
        let cols = if rows > 0 { values[0][0].len() } else { 0 };
        assert!(
            values.iter().all(|v| v.len() == rows && v.iter().all(|row| row.len() == cols)),
            "All input tiles must have the same shape (got {values:?})"
        );

        // Special case: matmul
        match self {
            ALUOp::MATMUL_FP32 | ALUOp::MATMUL_I32 => {
                match Tile::new(values[0].clone()).try_matmul(&Tile::new(values[1].clone())) {
                    Ok(result) => return Ok(result.data),
                    Err(_) => panic!("Unsupported scalar types in multiplication"),
                }
            },
            ALUOp::MATMUL_T_FP32 | ALUOp::MATMUL_T_I32 => {
                match Tile::new(values[0].clone()).try_matmul_t(&Tile::new(values[1].clone())) {
                    Ok(result) => return Ok(result.data),
                    Err(_) => panic!("Unsupported scalar types in multiplication"),
                }
            },
            _ => {}
        }

        let mut result = Vec::with_capacity(rows);
        for r in 0..rows {
            let mut row_result = Vec::with_capacity(cols);
            for c in 0..cols {
                let element: Vec<_> = values.iter().map(|v| &v[r][c]).collect();
                row_result.push(self.apply(&element)?);
            }
            result.push(row_result);
        }
        Ok(result)
    }

    pub fn apply(&self, values: &[&Scalar]) -> Result<Scalar, ()> {
        let res = match (self, &values[..]) {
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
            (Self::TANH_FP32, &[Scalar::FP32(x)]) => Scalar::FP32(x.tanh()),
            (Self::TANH_I32, &[Scalar::I32(x)]) => Scalar::FP32((*x as f32).tanh()),
            (Self::SCALE_ADD_FP32, &[Scalar::FP32(scale), Scalar::FP32(x), Scalar::FP32(y)]) => Scalar::FP32(scale * x + y),
            (Self::SCALE_ADD_I32, &[Scalar::I32(scale), Scalar::I32(x), Scalar::I32(y)]) => Scalar::I32(scale * x + y),
            (Self::SILU_FP32, &[Scalar::FP32(x)]) => Scalar::FP32(x / (1.0 + (-x).exp())),
            (Self::SILU_I32, &[Scalar::I32(x)]) => Scalar::FP32((*x as f32) / (1.0 + (-x as f32).exp())),
            _ => {
                return Err(());
            }
        };
        Ok(res)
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
        if let Scalar::I32(x) = r.unwrap() {
            assert_eq!(x, 15, "Failed addition.")
        } else {
            assert!(false, "Wrong resulting type.")
        }
    }
}
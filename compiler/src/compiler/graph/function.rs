use std::collections::HashMap;

use dam::types::StaticallySized;

#[derive(Debug, Copy, Clone, PartialEq, PartialOrd)]
pub enum Value {
    UInt(u32),
    Int(i32),
    Float(f32),
}

#[derive(Debug, Copy, Clone, PartialEq)]
pub enum ValueType {
    UInt,
    Int,
    Float,
    View,
    ViewView,
}

impl From<usize> for Value {
    fn from(v: usize) -> Self {
        Value::UInt(v as u32)
    }
}

impl TryInto<usize> for Value {
    type Error = &'static str;

    fn try_into(self) -> Result<usize, Self::Error> {
        match self {
            Value::UInt(v) => Ok(v as usize),
            Value::Int(v) => Ok(v as usize),
            _ => Err("Value not convertible"),
        }
    }
}

impl StaticallySized for Value {
    const SIZE: usize = std::mem::size_of::<Value>();
}

impl Default for Value {
    fn default() -> Self {
        Value::UInt(0)
    }
}

#[derive(Debug, Clone)]
pub struct TypelessFunction {
    pub operations: Vec<(Operation, Vec<usize>)>,
    pub n_inputs: usize,
    pub n_outputs: usize,
}

#[derive(Debug, Clone, PartialEq)]
pub struct RepeatStatic {
    pub op: BaseOp,
    pub expand_rank: usize,
    pub expand_size: usize,
}

#[derive(Clone, Debug, PartialEq)]
pub enum BaseOp {
    Variable(usize, ValueType),
    Constant(Value),
}

#[derive(Clone, Debug, PartialEq)]
pub enum Operation {
    Add(BaseOp, BaseOp),
    Sub(BaseOp, BaseOp),
    Mul(BaseOp, BaseOp),
    Div(BaseOp, BaseOp),
    Max(BaseOp, BaseOp),
    Min(BaseOp, BaseOp),
    Lt(BaseOp, BaseOp),
    Leq(BaseOp, BaseOp),
    Negate(BaseOp),
    ScaleAdd(BaseOp, BaseOp, BaseOp), // a * x + b, a being the accumulator
    Exp(BaseOp),
    Log(BaseOp),
    Square(BaseOp),
    Pow(BaseOp, BaseOp),
    Sin(BaseOp),
    Cos(BaseOp),
    Tanh(BaseOp),
    Silu(BaseOp),
    /// beta=1 softplus. Shape/token-flow support in dfsim; hardware lowering is not implemented.
    Softplus(BaseOp),
    Identity(BaseOp),
    /// Scalar routing conversions (Shuffle bucket masks are one-hot).
    ToConstInt(BaseOp),
    MultihotToU64(BaseOp),
    U64ToMultihot(BaseOp),
    MergeTopK(BaseOp, BaseOp, usize),
    TopKIdsToU64(BaseOp, usize),
    /// Logical score row / stream -> TopK selection.
    /// When `serial_stream == false`: emits one 256-bit MultiHot mask per tile (`lanes=0` before physical lowering).
    /// When `serial_stream == true`: streaming reduction over `rank` inner stream dims emitting `k` scalar `Uint64` index tiles.
    TopKMultihot {
        k: usize,
        width: usize,
        columns: usize,
        lanes: usize,
        rank: usize,
        serial_stream: bool,
        mock_file: Option<usize>,
    },
    Modulo(BaseOp, BaseOp),
    Matmul(BaseOp, BaseOp),
    MatmulT(BaseOp, BaseOp),
    RowWiseSum(BaseOp),
    RowWiseMax(BaseOp),
    Rsqrt(BaseOp),
    IsEqual(BaseOp, BaseOp),
    MaskRow(BaseOp),
    MaskCol(BaseOp),

    // todo: We should maybe remove those later.
    RepeatStatic(RepeatStatic),
    ExpandStatic(BaseOp, HashMap<usize, usize>),
    Permute {
        op: BaseOp,
        permute: Vec<usize>,
        transpose: bool,
    },

    RetileRow(BaseOp),
    RetileCol(BaseOp),

    // Cache and offset operations
    RowWiseAppend(BaseOp, BaseOp),           // Row-wise concatenation of tensors
    ColWiseAppend(BaseOp, BaseOp),           // Column-wise concatenation of tensors
    SetOffset(BaseOp, BaseOp),               // Apply offset to data (F32 data, U64 offset)
    CacheWriteAddrGen(BaseOp, BaseOp),       // Generate cache write addresses (two U64 values)
    SignalReqAllRead(BaseOp),                // Signal when all reads are complete (accumulation)
    CacheReadAddrGen(BaseOp, BaseOp),        // Generate cache read addresses (index + seq_len)
    FilterLastTile(BaseOp),                  // Filter based on sequence length
}

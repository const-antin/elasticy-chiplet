use crate::proto_driver::proto_headers::step_perf_ir_proto;
use crate::proto_driver::proto_headers::step_perf_ir_proto::data_type::Type;
use crate::proto_driver::proto_headers::step_perf_ir_proto::DataType;
use symbolica::{atom::Atom, parse};

#[derive(Debug, PartialEq, Eq, Clone)]
pub enum SymTileDim {
    Dynamic(Atom),
    Static(usize),
}

impl std::fmt::Display for SymTileDim {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            SymTileDim::Dynamic(atom) => write!(f, "{}", atom),
            SymTileDim::Static(val) => write!(f, "{}", val),
        }
    }
}

impl std::hash::Hash for SymTileDim {
    fn hash<H: std::hash::Hasher>(&self, state: &mut H) {
        match self {
            SymTileDim::Dynamic(atom) => {
                // Use string representation for hashing
                atom.to_string().hash(state);
            }
            SymTileDim::Static(val) => val.hash(state),
        }
    }
}

impl std::ops::Mul for SymTileDim {
    type Output = SymTileDim;

    fn mul(self, rhs: Self) -> Self::Output {
        match (self, rhs) {
            (SymTileDim::Static(a), SymTileDim::Static(b)) => SymTileDim::Static(a * b),
            (SymTileDim::Dynamic(a), SymTileDim::Static(b)) => SymTileDim::Dynamic(a * b),
            (SymTileDim::Static(a), SymTileDim::Dynamic(b)) => SymTileDim::Dynamic(b * a),
            (SymTileDim::Dynamic(a), SymTileDim::Dynamic(b)) => SymTileDim::Dynamic(a * b),
        }
    }
}

impl std::ops::Mul<usize> for SymTileDim {
    type Output = SymTileDim;

    fn mul(self, rhs: usize) -> Self::Output {
        match self {
            SymTileDim::Static(val) => SymTileDim::Static(val * rhs),
            SymTileDim::Dynamic(atom) => SymTileDim::Dynamic(atom * rhs),
        }
    }
}

impl std::ops::Div<usize> for SymTileDim {
    type Output = SymTileDim;

    fn div(self, rhs: usize) -> Self::Output {
        match self {
            SymTileDim::Static(val) => SymTileDim::Static(val / rhs),
            SymTileDim::Dynamic(atom) => SymTileDim::Dynamic(atom / rhs),
        }
    }
}

impl From<SymTileDim> for i32 {
    fn from(dim: SymTileDim) -> Self {
        match dim {
            SymTileDim::Static(val) => val as i32,
            SymTileDim::Dynamic(_) => panic!("Cannot convert SymTileDim::Dynamic to i32"),
        }
    }
}

pub fn to_usize_vec(v: &Vec<SymTileDim>) -> Option<Vec<usize>> {
    let mut result = Vec::new();
    for dim in v {
        match dim {
            SymTileDim::Static(val) => result.push(*val),
            SymTileDim::Dynamic(_) => return None,
        }
    }
    Some(result)
}

pub fn to_symbolic(datatype_pb: &Option<DataType>) -> [SymTileDim; 2] {
    match datatype_pb.clone().unwrap().r#type.clone().unwrap() {
        Type::F32(f32_tile) => {
            let symbolic_row_size = match f32_tile.row_size.clone().unwrap() {
                step_perf_ir_proto::f32::RowSize::RowStatic(row_size) => {
                    SymTileDim::Static(row_size as usize)
                }
                step_perf_ir_proto::f32::RowSize::RowDynamic(row_size) => {
                    SymTileDim::Dynamic(parse!(&row_size))
                }
            };
            let symbolic_col_size = match f32_tile.col_size.clone().unwrap() {
                step_perf_ir_proto::f32::ColSize::ColStatic(col_size) => {
                    SymTileDim::Static(col_size as usize)
                }
                step_perf_ir_proto::f32::ColSize::ColDynamic(col_size) => {
                    SymTileDim::Dynamic(parse!(&col_size))
                }
            };
            [symbolic_row_size, symbolic_col_size]
        }
        Type::U64(u64_tile) => {
            let symbolic_row_size = match u64_tile.row_size.clone().unwrap() {
                step_perf_ir_proto::u64::RowSize::RowStatic(row_size) => {
                    SymTileDim::Static(row_size as usize)
                }
                step_perf_ir_proto::u64::RowSize::RowDynamic(row_size) => {
                    SymTileDim::Dynamic(parse!(&row_size))
                }
            };
            let symbolic_col_size = match u64_tile.col_size.clone().unwrap() {
                step_perf_ir_proto::u64::ColSize::ColStatic(col_size) => {
                    SymTileDim::Static(col_size as usize)
                }
                step_perf_ir_proto::u64::ColSize::ColDynamic(col_size) => {
                    SymTileDim::Dynamic(parse!(&col_size))
                }
            };
            [symbolic_row_size, symbolic_col_size]
        }
        Type::Bool(bool_tile) => {
            let symbolic_row_size = match bool_tile.row_size.clone().unwrap() {
                step_perf_ir_proto::bool::RowSize::RowStatic(row_size) => {
                    SymTileDim::Static(row_size as usize)
                }
                step_perf_ir_proto::bool::RowSize::RowDynamic(row_size) => {
                    SymTileDim::Dynamic(parse!(&row_size))
                }
            };
            let symbolic_col_size = match bool_tile.col_size.clone().unwrap() {
                step_perf_ir_proto::bool::ColSize::ColStatic(col_size) => {
                    SymTileDim::Static(col_size as usize)
                }
                step_perf_ir_proto::bool::ColSize::ColDynamic(col_size) => {
                    SymTileDim::Dynamic(parse!(&col_size))
                }
            };
            [symbolic_row_size, symbolic_col_size]
        }
        Type::MultiHot(_multi_hot) => [
            SymTileDim::Static(1),
            SymTileDim::Static(1),
            // SymTileDim::Static(multi_hot.width as usize),
        ],
        Type::Index(index) => [
            SymTileDim::Static(1),
            SymTileDim::Static(index.width as usize),
        ],
        Type::Buffer(buffer) => {
            let inner_dt = match buffer.r#type.unwrap() {
                step_perf_ir_proto::buffer::Type::F32(f) => Type::F32(f),
                step_perf_ir_proto::buffer::Type::F16(f) => Type::F16(f),
                step_perf_ir_proto::buffer::Type::U64(f) => Type::U64(f),
            };
            let wrapped = Some(DataType { r#type: Some(inner_dt) });
            to_symbolic(&wrapped)
        }
        _ => panic!("Unsupported data type: {:?}", datatype_pb),
    }
}

/// Concrete scalar-tile constant value carried by IR nodes such as `ConstantGen`.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Tile {
    pub data: Vec<Vec<crate::compiler::scalar::Scalar>>,
}

impl Tile {
    pub fn new(data: Vec<Vec<crate::compiler::scalar::Scalar>>) -> Self {
        Self { data }
    }

    pub fn from_scalar(scalar: crate::compiler::scalar::Scalar) -> Self {
        Self {
            data: vec![vec![scalar]],
        }
    }
}

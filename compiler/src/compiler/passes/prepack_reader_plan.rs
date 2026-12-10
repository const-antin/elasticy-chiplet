//! Attach-time validation for address reader shapes used by [`super::prepack_df_sim`].
//! The actual walking logic now lives in
//! [`crate::compiler::df::operators::address_readers`] (BSV-matching stateful walkers).

use crate::compiler::graph::tile::SymTileDim;

#[derive(Debug, Clone)]
pub enum ReaderPlanError {
    TooManyTiles { n: usize, cap: usize },
    ShapeOverflow,
}

impl std::fmt::Display for ReaderPlanError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ReaderPlanError::TooManyTiles { n, cap } => {
                write!(f, "reader tile plan size {} exceeds cap {}", n, cap)
            }
            ReaderPlanError::ShapeOverflow => write!(f, "reader shape product overflow"),
        }
    }
}

const MAX_DIM: usize = 8;

/// BSV `derive_meta` shape → (active, extent) conversion.
fn dim_extent(d: &SymTileDim, dynamic_default: usize) -> (bool, u32) {
    match d {
        SymTileDim::Static(0) => (false, 1),
        SymTileDim::Static(n) => (true, (*n).max(1) as u32),
        SymTileDim::Dynamic(_) => (true, dynamic_default.max(1) as u32),
    }
}

/// Validate that the total tile count for a linear/dynamic reader doesn't exceed `max_tiles`.
pub fn validate_reader_shape(
    out_shape: &[SymTileDim],
    dynamic_default: usize,
    max_tiles: usize,
) -> Result<(), ReaderPlanError> {
    let mut total: usize = 1;
    for i in 0..out_shape.len().min(MAX_DIM) {
        let (a, e) = dim_extent(&out_shape[i], dynamic_default);
        if a {
            total = total
                .checked_mul(e as usize)
                .ok_or(ReaderPlanError::ShapeOverflow)?;
        }
    }
    if total > max_tiles {
        return Err(ReaderPlanError::TooManyTiles {
            n: total,
            cap: max_tiles,
        });
    }
    Ok(())
}

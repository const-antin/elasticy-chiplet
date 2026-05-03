//! Tile function types shared by map/accum operators.
use crate::hwsim::hwsim_df::data::Tile;

pub type UnaryTileFn = fn(Tile) -> Tile;
pub type BinaryTileFn = fn(Tile, Tile) -> Tile;

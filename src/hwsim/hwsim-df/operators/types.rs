//! Tile function types shared by map/accum operators.
use crate::hwsim::hwsim_df::data::Tile;

pub type UnaryTileFn = fn(Tile) -> Tile;
pub type BinaryTileFn = fn(Tile, Tile) -> Tile;

/// Decides keep (`true`)/drop (`false`) for the `idx`-th element (0-indexed,
/// counted internally by the consuming operator) of a stream — e.g. `Filter`.
/// A boxed closure (not a plain `fn`) so callers can capture config like
/// `Scan`'s `(inclusive, tc)`.
pub type CounterPredicate = Box<dyn Fn(usize) -> bool + Send + Sync>;
